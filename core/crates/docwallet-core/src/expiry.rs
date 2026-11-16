//! Document validity status relative to a reference day.

use crate::date::Date;
use crate::template::DocumentType;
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

/// Day on which a reminder `days_before` the expiry should fire. If that day is already past but
/// the document has not expired yet (it was added inside its reminder window), the reminder fires
/// `today`. `None` only when the document has already expired (`expiry < today`).
pub fn reminder_date(expiry: Date, days_before: u32, today: Date) -> Option<Date> {
    if expiry < today {
        return None;
    }
    Some(expiry.add_days(-i64::from(days_before)).max(today))
}

/// Months of passport validity beyond the trip date that many countries require.
const PASSPORT_VALIDITY_MONTHS: i32 = 6;

/// Whether a document is usable for a trip on `trip_date`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum TripValidity {
    NoExpiry,
    /// The document expires before the trip date.
    ExpiredBeforeTrip,
    /// Valid on the trip date but for less than the 6 months many countries require of passports.
    ShortValidity {
        days_after_trip: i64,
    },
    Valid {
        days_after_trip: i64,
    },
}

/// A document is valid through the whole of its expiry day, so one expiring on the trip date is
/// `Valid`/`ShortValidity` with `days_after_trip == 0`. The 6-month rule applies only to passports.
pub fn trip_validity(document_type: DocumentType, expiry: Option<Date>, trip_date: Date) -> TripValidity {
    let Some(expiry) = expiry else {
        return TripValidity::NoExpiry;
    };
    let days_after_trip = trip_date.days_until(expiry);
    if days_after_trip < 0 {
        TripValidity::ExpiredBeforeTrip
    } else if document_type == DocumentType::Passport
        && expiry < trip_date.add_months(PASSPORT_VALIDITY_MONTHS)
    {
        TripValidity::ShortValidity { days_after_trip }
    } else {
        TripValidity::Valid { days_after_trip }
    }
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
        assert_eq!(reminder_date(d("2026-01-31"), 30, today), Some(today));
    }

    #[test]
    fn reminder_inside_the_window_fires_today() {
        let today = d("2026-01-01");
        // Added 14 days before expiry with a 30-day reminder: remind now rather than never.
        assert_eq!(reminder_date(d("2026-01-15"), 30, today), Some(today));
        assert_eq!(
            reminder_date(d("2026-01-01"), 30, today),
            Some(today),
            "expires today"
        );
        assert_eq!(reminder_date(d("2026-01-01"), 0, today), Some(today));
        assert_eq!(reminder_date(d("2025-12-31"), 30, today), None, "already expired");
        assert_eq!(reminder_date(d("2025-12-31"), 0, today), None);
    }

    #[test]
    fn trip_validity_rules() {
        use DocumentType::{NationalId, Passport};
        let trip = d("2026-03-01");
        assert_eq!(trip_validity(Passport, None, trip), TripValidity::NoExpiry);
        assert_eq!(
            trip_validity(Passport, Some(d("2026-02-28")), trip),
            TripValidity::ExpiredBeforeTrip
        );
        assert_eq!(
            trip_validity(NationalId, Some(d("2026-02-28")), trip),
            TripValidity::ExpiredBeforeTrip
        );
        // Valid through the whole of its expiry day.
        assert_eq!(
            trip_validity(Passport, Some(trip), trip),
            TripValidity::ShortValidity { days_after_trip: 0 }
        );
        assert_eq!(
            trip_validity(NationalId, Some(trip), trip),
            TripValidity::Valid { days_after_trip: 0 }
        );
        // Six-month boundary: trip + 6 months is 2026-09-01.
        assert_eq!(
            trip_validity(Passport, Some(d("2026-08-31")), trip),
            TripValidity::ShortValidity { days_after_trip: 183 }
        );
        assert_eq!(
            trip_validity(Passport, Some(d("2026-09-01")), trip),
            TripValidity::Valid { days_after_trip: 184 }
        );
        // Only passports are held to the six-month rule.
        assert_eq!(
            trip_validity(NationalId, Some(d("2026-04-01")), trip),
            TripValidity::Valid { days_after_trip: 31 }
        );
        // Month-end trips clamp: 2026-08-31 + 6 months is 2027-02-28.
        let trip = d("2026-08-31");
        assert_eq!(
            trip_validity(Passport, Some(d("2027-02-27")), trip),
            TripValidity::ShortValidity { days_after_trip: 180 }
        );
        assert_eq!(
            trip_validity(Passport, Some(d("2027-02-28")), trip),
            TripValidity::Valid { days_after_trip: 181 }
        );
    }

    #[test]
    fn trip_validity_serde_shape() {
        let json = serde_json::to_string(&TripValidity::ShortValidity { days_after_trip: 3 });
        assert_eq!(
            json.unwrap(),
            r#"{"status":"short_validity","days_after_trip":3}"#
        );
    }
}
