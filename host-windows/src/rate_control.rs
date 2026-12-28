//! 根据控制端 RTCP 反馈（丢包率 / NACK / PLI）决定何时补发关键帧、何时升降码率档位。
//! 纯状态机，不触碰网络与编码器，便于单元测试。

use crate::capture::StreamSettings;
use std::time::{Duration, Instant};

/// 相对用户所选码率的百分比；第 2 级起同时把 120Hz 降为 60Hz
const LEVEL_PERCENT: [u32; 6] = [100, 70, 50, 35, 25, 15];
const REDUCED_FPS_LEVEL: usize = 2;
const MIN_BITRATE_KBPS: u32 = 2000;

const HIGH_LOSS: f64 = 0.04;
const SEVERE_LOSS: f64 = 0.10;
/// 重传后仍丢失的比例低于此值才算稳定；能被重传补回的零星丢包或乱序不妨碍回升
const CLEAN_UNRECOVERED_LOSS: f64 = 0.01;

/// 降档后等待新码率生效再评估，避免用旧码率造成的丢包连续降档
const SETTLE: Duration = Duration::from_secs(2);
const MIN_UPGRADE_HOLD: Duration = Duration::from_secs(10);
const MAX_UPGRADE_HOLD: Duration = Duration::from_secs(120);
const KEYFRAME_MIN_INTERVAL: Duration = Duration::from_millis(700);

/// 一个统计周期（约 1 秒）内的反馈汇总
#[derive(Debug, Default, Clone, Copy)]
pub struct FeedbackWindow {
    /// 丢包率 0.0 ~ 1.0（含已被重传补回的包）
    pub loss: f64,
    /// 重传后仍未收到的比例，反映链路实际能承载的码率
    pub unrecovered_loss: f64,
    /// 本周期内是否收到过关键帧请求
    pub keyframe_requested: bool,
}

pub struct RateController {
    level: usize,
    high_loss_streak: u32,
    clean_since: Option<Instant>,
    last_change: Option<Instant>,
    last_upgrade: Option<Instant>,
    upgrade_hold: Duration,
    last_keyframe: Option<Instant>,
}

impl RateController {
    pub fn new() -> Self {
        Self {
            level: 0,
            high_loss_streak: 0,
            clean_since: None,
            last_change: None,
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
        *self = Self::new();
    }

    /// 是否应立即补发关键帧（限频，避免持续丢包时不停重启编码器）
    pub fn allow_keyframe(&mut self, now: Instant) -> bool {
        if self
            .last_keyframe
            .is_some_and(|t| now.duration_since(t) < KEYFRAME_MIN_INTERVAL)
        {
            return false;
        }
        self.last_keyframe = Some(now);
        true
    }

    /// 处理一个统计周期；档位变化时返回 true
    pub fn on_window(&mut self, now: Instant, w: FeedbackWindow) -> bool {
        if w.loss >= HIGH_LOSS {
            self.clean_since = None;
            self.high_loss_streak += 1;
        } else {
            self.high_loss_streak = 0;
            if w.unrecovered_loss < CLEAN_UNRECOVERED_LOSS && !w.keyframe_requested {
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
            // 链路明显不够：按实际送达比例留 10% 余量，一次降到位
            let deliverable = LEVEL_PERCENT[self.level] as f64 * (1.0 - w.unrecovered_loss) * 0.9;
            LEVEL_PERCENT
                .iter()
                .position(|p| *p as f64 <= deliverable)
                .unwrap_or(last)
                .max(self.level + 1)
        } else if self.high_loss_streak >= 2
            && (self.level < REDUCED_FPS_LEVEL || w.unrecovered_loss >= CLEAN_UNRECOVERED_LOSS)
        {
            // 重传能补回的丢包（如 Wi-Fi 随机丢包）继续降码率也无济于事，最多降到 50%
            self.level + 1
        } else {
            self.level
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
            self.last_change = Some(now);
            return true;
        }

        if self.level > 0
            && self
                .clean_since
                .is_some_and(|t| now.duration_since(t) >= self.upgrade_hold)
        {
            self.level -= 1;
            self.clean_since = Some(now);
            self.last_change = Some(now);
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
        if self.level >= REDUCED_FPS_LEVEL {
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
                    keyframe_requested: false,
                },
            );
        }
        c.level()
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
        assert_eq!((s.bitrate_kbps, s.fps), (3600, 60));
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
