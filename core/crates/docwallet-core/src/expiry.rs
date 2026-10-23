//! Document validity status relative to a reference day.

use crate::date::Date;
use serde::{Deserialize, Serialize};

pub const DEFAULT_WARNING_DAYS: u32 = 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ExpiryStatus {
    NoExpiry,
    Valid {
        days_remaining: i64,
    },
    /// Expires within the warning window; `days_remaining == 0` means expires today.
    ExpiringSoon {
        days_remaining: i64,
    },
    Expired {
        days_ago: i64,
    },
}

/// A document is valid through the whole of its expiry day and expired from the next day.
pub fn expiry_status(expiry: Option<Date>, today: Date, warning_days: u32) -> ExpiryStatus {
    let Some(expiry) = expiry else {
        return ExpiryStatus::NoExpiry;
    };
    let days = today.days_until(expiry);
    if days < 0 {
        ExpiryStatus::Expired { days_ago: -days }
    } else if days <= i64::from(warning_days) {
        ExpiryStatus::ExpiringSoon { days_remaining: days }
    } else {
        ExpiryStatus::Valid { days_remaining: days }
    }
}

/// Day on which a reminder `days_before` the expiry should fire, or `None` if it is already past.
pub fn reminder_date(expiry: Date, days_before: u32, today: Date) -> Option<Date> {
    let date = expiry.add_days(-i64::from(days_before));
    (date >= today).then_some(date)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(s: &str) -> Date {
        Date::parse_iso(s).unwrap()
    }

    #[test]
    fn boundaries() {
        let today = d("2026-01-01");
        assert_eq!(expiry_status(None, today, 30), ExpiryStatus::NoExpiry);
        assert_eq!(
            expiry_status(Some(d("2026-01-01")), today, 30),
            ExpiryStatus::ExpiringSoon { days_remaining: 0 }
        );
        assert_eq!(
            expiry_status(Some(d("2025-12-31")), today, 30),
            ExpiryStatus::Expired { days_ago: 1 }
        );
        assert_eq!(
            expiry_status(Some(d("2026-01-31")), today, 30),
            ExpiryStatus::ExpiringSoon { days_remaining: 30 }
        );
        assert_eq!(
            expiry_status(Some(d("2026-02-01")), today, 30),
            ExpiryStatus::Valid { days_remaining: 31 }
        );
        assert_eq!(
            expiry_status(Some(d("2026-01-02")), today, 0),
            ExpiryStatus::Valid { days_remaining: 1 }
        );
    }

    #[test]
    fn leap_year_span() {
        let s = expiry_status(Some(d("2024-03-01")), d("2024-02-28"), 0);
        assert_eq!(s, ExpiryStatus::Valid { days_remaining: 2 });
    }

    #[test]
    fn reminders() {
        let today = d("2026-01-01");
        assert_eq!(reminder_date(d("2026-03-01"), 30, today), Some(d("2026-01-30")));
        assert_eq!(reminder_date(d("2026-01-15"), 30, today), None);
        assert_eq!(reminder_date(d("2026-01-31"), 30, today), Some(today));
    }
}
