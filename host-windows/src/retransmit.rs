//! 限制 WebRTC 库对 NACK 的重传。库会对每次 NACK 无条件重发，链路拥堵时控制端反复请求仍在排队的包，
//! 重传量可达正常画面的数倍，使拥堵无法自行消退。

use async_trait::async_trait;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use webrtc::interceptor::stream_info::StreamInfo;
use webrtc::interceptor::{
    Attributes, Error, Interceptor, InterceptorBuilder, RTCPReader, RTCPWriter, RTPReader,
    RTPWriter,
};
use webrtc::rtp::packet::Packet;

type InterceptorResult<T> = std::result::Result<T, Error>;

/// 重传量不超过正常发送量的 1/4；丢包更严重时应降码率并补发关键帧，而不是重传
const BUDGET_DIVISOR: usize = 4;
const MAX_BUDGET_BYTES: usize = 128 * 1024;
const MIN_RESEND_INTERVAL: Duration = Duration::from_millis(20);
/// 重传记录超过此数量时清理过期项
const MAX_TRACKED: usize = 4096;

/// 由 RTCP 反馈更新的往返时延，供重传间隔使用
#[derive(Default)]
pub struct LinkRtt(AtomicU32);

impl LinkRtt {
    pub fn set(&self, rtt: Duration) {
        self.0
            .store(rtt.as_millis().min(5000) as u32, Ordering::Relaxed);
    }

    fn get(&self) -> Duration {
        Duration::from_millis(self.0.load(Ordering::Relaxed) as u64)
    }
}

struct Limiter {
    highest_seq: Option<u16>,
    budget: usize,
    resent: HashMap<u16, Instant>,
}

impl Limiter {
    fn new() -> Self {
        Self {
            highest_seq: None,
            budget: MAX_BUDGET_BYTES / 2,
            resent: HashMap::new(),
        }
    }

    /// 是否放行该包。序号向前推进的是新包，始终放行；其余为重传
    fn allow(&mut self, now: Instant, seq: u16, len: usize, rtt: Duration) -> bool {
        let is_new = self
            .highest_seq
            .map_or(true, |h| (seq.wrapping_sub(h) as i16) > 0);
        if is_new {
            self.highest_seq = Some(seq);
            self.budget = (self.budget + len / BUDGET_DIVISOR).min(MAX_BUDGET_BYTES);
            // 序号会回绕，新包占用该序号后旧记录失效
            self.resent.remove(&seq);
            return true;
        }
        // 上一次重传还没来得及送达就再次请求，重发只会加重拥堵
        let interval = (rtt * 5 / 4).max(MIN_RESEND_INTERVAL);
        if self
            .resent
            .get(&seq)
            .is_some_and(|t| now.duration_since(*t) < interval)
            || self.budget < len
        {
            return false;
        }
        if self.resent.len() >= MAX_TRACKED {
            self.resent
                .retain(|_, t| now.duration_since(*t) < interval);
        }
        self.budget -= len;
        self.resent.insert(seq, now);
        true
    }
}

struct LimitedWriter {
    next: Arc<dyn RTPWriter + Send + Sync>,
    limiter: Mutex<Limiter>,
    rtt: Arc<LinkRtt>,
}

#[async_trait]
impl RTPWriter for LimitedWriter {
    async fn write(&self, pkt: &Packet, attributes: &Attributes) -> InterceptorResult<usize> {
        let len = pkt.payload.len();
        let allowed = self.limiter.lock().unwrap().allow(
            Instant::now(),
            pkt.header.sequence_number,
            len,
            self.rtt.get(),
        );
        if allowed {
            self.next.write(pkt, attributes).await
        } else {
            Ok(0)
        }
    }
}

/// 必须先于默认拦截器注册，才能位于重传器与网络之间
pub struct RetransmitLimiter {
    rtt: Arc<LinkRtt>,
}

impl RetransmitLimiter {
    pub fn new(rtt: Arc<LinkRtt>) -> Self {
        Self { rtt }
    }
}

impl InterceptorBuilder for RetransmitLimiter {
    fn build(&self, _id: &str) -> InterceptorResult<Arc<dyn Interceptor + Send + Sync>> {
        Ok(Arc::new(Self::new(Arc::clone(&self.rtt))))
    }
}

#[async_trait]
impl Interceptor for RetransmitLimiter {
    async fn bind_rtcp_reader(
        &self,
        reader: Arc<dyn RTCPReader + Send + Sync>,
    ) -> Arc<dyn RTCPReader + Send + Sync> {
        reader
    }

    async fn bind_rtcp_writer(
        &self,
        writer: Arc<dyn RTCPWriter + Send + Sync>,
    ) -> Arc<dyn RTCPWriter + Send + Sync> {
        writer
    }

    async fn bind_local_stream(
        &self,
        _info: &StreamInfo,
        writer: Arc<dyn RTPWriter + Send + Sync>,
    ) -> Arc<dyn RTPWriter + Send + Sync> {
        Arc::new(LimitedWriter {
            next: writer,
            limiter: Mutex::new(Limiter::new()),
            rtt: Arc::clone(&self.rtt),
        })
    }

    async fn unbind_local_stream(&self, _info: &StreamInfo) {}

    async fn bind_remote_stream(
        &self,
        _info: &StreamInfo,
        reader: Arc<dyn RTPReader + Send + Sync>,
    ) -> Arc<dyn RTPReader + Send + Sync> {
        reader
    }

    async fn unbind_remote_stream(&self, _info: &StreamInfo) {}

    async fn close(&self) -> InterceptorResult<()> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LEN: usize = 1200;

    #[test]
    fn repeated_nacks_within_one_round_trip_are_resent_once() {
        let (mut l, t) = (Limiter::new(), Instant::now());
        let rtt = Duration::from_millis(100);
        for seq in [65534, 65535, 0, 1] {
            assert!(l.allow(t, seq, LEN, rtt), "新包（含序号回绕）始终放行");
        }
        assert!(l.allow(t, 65535, LEN, rtt));
        assert!(!l.allow(t + Duration::from_millis(60), 65535, LEN, rtt));
        assert!(l.allow(t + Duration::from_millis(130), 65535, LEN, rtt));
    }

    #[test]
    fn retransmissions_are_capped_but_light_loss_is_fully_repaired() {
        let (mut l, mut t) = (Limiter::new(), Instant::now());
        let resend = |l: &mut Limiter, t: &mut Instant, percent: u32| {
            let (mut asked, mut sent) = (0, 0);
            for i in 0..20_000u32 {
                *t += Duration::from_micros(500);
                let seq = l.highest_seq.unwrap_or(0).wrapping_add(1);
                assert!(l.allow(*t, seq, LEN, Duration::ZERO));
                if i % 100 < percent {
                    asked += 1;
                    sent += l.allow(*t, seq, LEN, Duration::ZERO) as u32;
                }
            }
            (asked, sent)
        };
        let (asked, sent) = resend(&mut l, &mut t, 10);
        assert_eq!(asked, sent);
        let (_, sent) = resend(&mut l, &mut t, 100);
        assert!(sent < 5_200, "{sent}");
    }
}
