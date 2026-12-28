//! 根据控制端 RTCP 反馈（往返时延 / 丢包率 / NACK / PLI）决定何时补发关键帧、何时升降码率档位。
//! 纯状态机，不触碰网络与编码器，便于单元测试。

use crate::capture::StreamSettings;
use std::time::{Duration, Instant};

/// 相对用户所选码率的百分比；第 2 级起同时把 120Hz 降为 60Hz
const LEVEL_PERCENT: [u32; 8] = [100, 70, 50, 35, 25, 15, 8, 4];
const REDUCED_FPS_LEVEL: usize = 2;
/// 从此档起降为 30Hz，把有限的码率留给清晰度
const MINIMAL_FPS_LEVEL: usize = 6;
const MIN_BITRATE_KBPS: u32 = 800;

/// 往返时延超出平时水平这么多，说明数据正在网络中排队（通常早于丢包出现）
const HIGH_DELAY: Duration = Duration::from_millis(80);
/// 超过此值时一个周期就降档，不再等待确认
const SEVERE_DELAY: Duration = Duration::from_millis(250);
/// 低于此值才算排队已消退，允许回升
const CLEAR_DELAY: Duration = Duration::from_millis(40);
/// 基线每个周期最多上移这么多，使网络路径改变后能逐渐适应新的正常时延
const BASELINE_CREEP: Duration = Duration::from_millis(5);
/// 发送量低于此值时，时延升高并非画面数据造成，降码率无济于事
const MIN_CONGESTING_KBPS: u32 = 700;
/// 依据不够确切时一次最多降的档数，避免无线网络的短暂抖动把画质直接打到底
const MAX_STEP: usize = 2;

const HIGH_LOSS: f64 = 0.04;
const SEVERE_LOSS: f64 = 0.10;
/// 重传后仍丢失的比例低于此值才算稳定；能被重传补回的零星丢包或乱序不妨碍回升
const CLEAN_UNRECOVERED_LOSS: f64 = 0.01;

/// 降档后等待新码率生效再评估，避免用旧码率造成的丢包连续降档
const SETTLE: Duration = Duration::from_secs(2);
const MIN_UPGRADE_HOLD: Duration = Duration::from_secs(10);
/// 刚降过档时，反馈里还混有旧码率造成的丢包，此期间每次最多再降 MAX_STEP 档
const RECENT_DROP: Duration = Duration::from_secs(6);
/// 从此档起画质已明显受损，回升只等三分之一时间
const FAST_RECOVERY_LEVEL: usize = 4;
const MAX_UPGRADE_HOLD: Duration = Duration::from_secs(120);
const KEYFRAME_MIN_INTERVAL: Duration = Duration::from_millis(700);

/// 一个统计周期（约 1 秒）内的反馈汇总
#[derive(Debug, Default, Clone, Copy)]
pub struct FeedbackWindow {
    /// 丢包率 0.0 ~ 1.0（含已被重传补回的包）
    pub loss: f64,
    /// 重传后仍未收到的比例，反映链路实际能承载的码率
    pub unrecovered_loss: f64,
    /// 本周期测得的最小往返时延
    pub rtt: Option<Duration>,
    /// 本周期实际发送的画面码率
    pub sent_kbps: u32,
    /// 本周期内是否收到过关键帧请求
    pub keyframe_requested: bool,
}

pub struct RateController {
    level: usize,
    high_loss_streak: u32,
    high_delay_streak: u32,
    base_rtt: Option<Duration>,
    last_rtt: Duration,
    clean_since: Option<Instant>,
    last_change: Option<Instant>,
    last_drop: Option<Instant>,
    last_upgrade: Option<Instant>,
    upgrade_hold: Duration,
    last_keyframe: Option<Instant>,
}

impl RateController {
    pub fn new() -> Self {
        Self {
            level: 0,
            high_loss_streak: 0,
            high_delay_streak: 0,
            base_rtt: None,
            last_rtt: Duration::ZERO,
            clean_since: None,
            last_change: None,
            last_drop: None,
            last_upgrade: None,
            upgrade_hold: MIN_UPGRADE_HOLD,
            last_keyframe: None,
        }
    }

    pub fn level(&self) -> usize {
        self.level
    }

    /// 用户主动切换画质后从所选档位重新开始评估
    pub fn reset(&mut self) {
        *self = Self {
            // 时延基线是链路属性，与画质无关
            base_rtt: self.base_rtt,
            last_rtt: self.last_rtt,
            ..Self::new()
        };
    }

    /// 更新时延基线，返回当前超出基线的排队时延
    fn queuing_delay(&mut self, rtt: Option<Duration>) -> Duration {
        let Some(rtt) = rtt else {
            return Duration::ZERO;
        };
        self.last_rtt = rtt;
        let base = self.base_rtt.map_or(rtt, |b| rtt.min(b + BASELINE_CREEP));
        self.base_rtt = Some(base);
        rtt - base
    }

    /// 时延升高时的目标档位：降到实际发送量的八成以下，使已排队的数据能够消化
    fn delay_target(&self, sent_kbps: u32, base_kbps: u32) -> usize {
        LEVEL_PERCENT
            .iter()
            .position(|p| base_kbps * p / 100 <= sent_kbps * 4 / 5)
            .unwrap_or(LEVEL_PERCENT.len() - 1)
            .clamp(self.level + 1, self.level + MAX_STEP)
    }

    /// 是否应立即补发关键帧（限频，避免持续丢包时不停重启编码器）
    pub fn allow_keyframe(&mut self, now: Instant) -> bool {
        // 上一个关键帧可能还在路上，至少等一个往返，避免关键帧叠加在拥堵上
        let interval = KEYFRAME_MIN_INTERVAL.max(self.last_rtt + Duration::from_millis(300));
        if self
            .last_keyframe
            .is_some_and(|t| now.duration_since(t) < interval)
        {
            return false;
        }
        self.last_keyframe = Some(now);
        true
    }

    /// 处理一个统计周期（base_kbps 为用户所选码率）；档位变化时返回 true
    pub fn on_window(&mut self, now: Instant, w: FeedbackWindow, base_kbps: u32) -> bool {
        let queuing = self.queuing_delay(w.rtt);
        if queuing >= HIGH_DELAY && w.sent_kbps >= MIN_CONGESTING_KBPS {
            self.high_delay_streak += if queuing >= SEVERE_DELAY { 2 } else { 1 };
        } else {
            self.high_delay_streak = 0;
        }
        if w.loss >= HIGH_LOSS {
            self.clean_since = None;
            self.high_loss_streak += 1;
        } else {
            self.high_loss_streak = 0;
            if w.unrecovered_loss < CLEAN_UNRECOVERED_LOSS
                && !w.keyframe_requested
                && queuing < CLEAR_DELAY
            {
                self.clean_since.get_or_insert(now);
            } else {
                self.clean_since = None;
            }
        }

        let settled = self
            .last_change
            .map_or(true, |t| now.duration_since(t) >= SETTLE);
        let last = LEVEL_PERCENT.len() - 1;
        let target = if w.unrecovered_loss >= SEVERE_LOSS {
            // 链路明显不够：按实际送达量留 10% 余量，一次降到位。
            // 画面较静时发送量远低于上限，不足以代表链路能力，因此至少按上限的 1/3 估算
            let cap = LEVEL_PERCENT[self.level] as f64;
            let sent = match w.sent_kbps {
                0 => cap,
                kbps => (kbps as f64 * 100.0 / base_kbps.max(1) as f64).clamp(cap / 3.0, cap),
            };
            let deliverable = sent * (1.0 - w.unrecovered_loss) * 0.9;
            let max_step = match self.last_drop {
                Some(t) if now.duration_since(t) < RECENT_DROP => MAX_STEP,
                _ => last,
            };
            LEVEL_PERCENT
                .iter()
                .position(|p| *p as f64 <= deliverable)
                .unwrap_or(last)
                .clamp(self.level + 1, self.level + max_step)
        } else if self.high_loss_streak >= 2
            && (self.level < REDUCED_FPS_LEVEL || w.unrecovered_loss >= CLEAN_UNRECOVERED_LOSS)
        {
            // 重传能补回的丢包（如 Wi-Fi 随机丢包）继续降码率也无济于事，最多降到 50%
            self.level + 1
        } else {
            self.level
        };
        let target = if self.high_delay_streak >= 2 {
            target.max(self.delay_target(w.sent_kbps, base_kbps))
        } else {
            target
        }
        .min(last);

        if target > self.level && settled {
            // 刚升档就又丢包：说明已触顶，下次升档前等待更久
            if self
                .last_upgrade
                .is_some_and(|t| now.duration_since(t) < MIN_UPGRADE_HOLD)
            {
                self.upgrade_hold = (self.upgrade_hold * 2).min(MAX_UPGRADE_HOLD);
            }
            self.level = target;
            self.high_loss_streak = 0;
            self.high_delay_streak = 0;
            self.last_change = Some(now);
            self.last_drop = Some(now);
            // 切换档位本身就会产生关键帧
            self.last_keyframe = Some(now);
            return true;
        }

        let hold = if self.level >= FAST_RECOVERY_LEVEL {
            self.upgrade_hold / 3
        } else {
            self.upgrade_hold
        };
        if self.level > 0
            && self
                .clean_since
                .is_some_and(|t| now.duration_since(t) >= hold)
        {
            self.level -= 1;
            self.clean_since = Some(now);
            self.last_change = Some(now);
            self.last_keyframe = Some(now);
            self.last_upgrade = Some(now);
            return true;
        }
        false
    }

    /// 将当前档位应用到用户所选画质
    pub fn apply(&self, base: &StreamSettings) -> StreamSettings {
        let mut s = base.clone();
        if self.level > 0 {
            s.bitrate_kbps = (base.bitrate_kbps * LEVEL_PERCENT[self.level] / 100)
                .max(MIN_BITRATE_KBPS.min(base.bitrate_kbps));
            s.limit_bursts = true;
        }
        if self.level >= MINIMAL_FPS_LEVEL {
            s.fps = base.fps.min(30);
        } else if self.level >= REDUCED_FPS_LEVEL {
            s.fps = base.fps.min(60);
        }
        s
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(c: &mut RateController, t: &mut Instant, secs: u32, loss: f64) -> usize {
        run_with(c, t, secs, loss, 0.0)
    }

    fn run_with(
        c: &mut RateController,
        t: &mut Instant,
        secs: u32,
        loss: f64,
        unrecovered_loss: f64,
    ) -> usize {
        for _ in 0..secs {
            *t += Duration::from_secs(1);
            c.on_window(
                *t,
                FeedbackWindow {
                    loss,
                    unrecovered_loss,
                    ..Default::default()
                },
                24000,
            );
        }
        c.level()
    }

    fn run_delay(
        c: &mut RateController,
        t: &mut Instant,
        secs: u32,
        rtt_ms: u64,
        sent_kbps: u32,
    ) -> usize {
        for _ in 0..secs {
            *t += Duration::from_secs(1);
            c.on_window(
                *t,
                FeedbackWindow {
                    rtt: Some(Duration::from_millis(rtt_ms)),
                    sent_kbps,
                    ..Default::default()
                },
                24000,
            );
        }
        c.level()
    }

    #[test]
    fn queuing_delay_lowers_bitrate_before_any_loss_and_recovers() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        assert_eq!(run_delay(&mut c, &mut t, 5, 5, 20000), 0);
        assert_eq!(run_delay(&mut c, &mut t, 1, 150, 20000), 0, "单次小尖峰不降档");
        assert_eq!(run_delay(&mut c, &mut t, 1, 400, 20000), 2);
        assert_eq!(run_delay(&mut c, &mut t, 2, 400, 9000), 4);
        assert_eq!(run_delay(&mut c, &mut t, 60, 5, 5000), 0);
    }

    #[test]
    fn delay_not_caused_by_video_is_ignored() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        run_delay(&mut c, &mut t, 3, 5, 200);
        assert_eq!(run_delay(&mut c, &mut t, 10, 900, 200), 0);
    }

    #[test]
    fn baseline_adapts_when_path_becomes_permanently_longer() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        run_delay(&mut c, &mut t, 5, 5, 8000);
        assert!(run_delay(&mut c, &mut t, 10, 200, 8000) > 0);
        assert_eq!(run_delay(&mut c, &mut t, 180, 200, 800), 0);
    }

    #[test]
    fn single_loss_spike_does_not_change_level() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        assert_eq!(run(&mut c, &mut t, 1, 0.06), 0);
        assert_eq!(run(&mut c, &mut t, 5, 0.0), 0);
    }

    #[test]
    fn sustained_loss_steps_down_to_floor_and_reduces_fps() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        assert_eq!(run(&mut c, &mut t, 2, 0.06), 1);
        assert_eq!(run(&mut c, &mut t, 6, 0.06), REDUCED_FPS_LEVEL);
        assert_eq!(
            run_with(&mut c, &mut t, 60, 0.06, 0.02),
            LEVEL_PERCENT.len() - 1
        );
        let s = c.apply(&StreamSettings::default());
        assert_eq!((s.bitrate_kbps, s.fps), (960, 30));
        assert!(s.limit_bursts);
    }

    #[test]
    fn severe_loss_jumps_straight_to_what_the_link_can_carry() {
        // 24 Mbps 只送达 38%（约 9 Mbps）-> 一次降到 25%（6 Mbps）
        let (mut c, mut t) = (RateController::new(), Instant::now());
        assert_eq!(run_with(&mut c, &mut t, 1, 0.9, 0.62), 4);
    }

    #[test]
    fn recovers_when_clean_and_backs_off_after_failed_upgrade() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        run(&mut c, &mut t, 2, 0.06);
        assert_eq!(run(&mut c, &mut t, 9, 0.0), 1);
        assert_eq!(run(&mut c, &mut t, 3, 0.0), 0);
        // 升档后立即再次丢包：降一档，且这次 12 秒不足以再升档
        assert_eq!(run(&mut c, &mut t, 2, 0.06), 1);
        assert_eq!(run(&mut c, &mut t, 12, 0.0), 1);
        assert_eq!(run(&mut c, &mut t, 12, 0.0), 0);
    }

    #[test]
    fn recoverable_background_loss_does_not_block_recovery() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        assert_eq!(run_with(&mut c, &mut t, 1, 0.9, 0.62), 4);
        assert_eq!(run_with(&mut c, &mut t, 60, 0.03, 0.0), 0);
    }

    #[test]
    fn low_bitrate_preset_is_never_raised_and_keyframes_are_rate_limited() {
        let (mut c, mut t) = (RateController::new(), Instant::now());
        run(&mut c, &mut t, 60, 0.2);
        let base = StreamSettings {
            fps: 30,
            bitrate_kbps: 4000,
            ..Default::default()
        };
        let s = c.apply(&base);
        assert_eq!((s.bitrate_kbps, s.fps), (2000, 30));

        assert!(c.allow_keyframe(t));
        assert!(!c.allow_keyframe(t + Duration::from_millis(300)));
        assert!(c.allow_keyframe(t + Duration::from_millis(800)));
    }
}
