//! Windows x64 pilot. Numeric inputs are calendar days within the example month.
use addin1c::{create_component, destroy_component, name, AddinResult, AttachType, CStr1C,
    MethodInfo, Methods, ParamValue, SimpleAddin, Variant};
use std::ffi::{c_int, c_long, c_void};

const CLASS: &CStr1C = name!("PlanDates");

fn late_days(start: i32, duration: i32, today: i32, done: bool) -> Result<i32, &'static str> {
    if !(1..=31).contains(&start) || !(1..=31).contains(&today)
        || !(1..=32-start).contains(&duration) {
        return Err("invalid calendar interval");
    }
    Ok(if done { 0 } else { (today - (start + duration - 1)).max(0) })
}

fn integer(arg: &Variant) -> Result<i32, &'static str> {
    match arg.get() {
        ParamValue::I32(n) => Ok(n),
        ParamValue::F64(n) if n.is_finite() && n.fract() == 0.0 && (1.0..=31.0).contains(&n) => Ok(n as i32),
        _ => Err("expected an integer day"),
    }
}

struct PlanDates;

impl SimpleAddin for PlanDates {
    fn name() -> &'static CStr1C { CLASS }
    fn methods() -> &'static [MethodInfo<Self>] {
        const METHODS: &[MethodInfo<PlanDates>] = &[
            MethodInfo {
                name: name!("LateDays"),
                method: Methods::Method4(|_, start, days, today, closed, answer| -> AddinResult {
                    answer.set_i32(late_days(integer(start)?, integer(days)?, integer(today)?, closed.get_bool()?)?);
                    Ok(())
                }),
            },
            MethodInfo {
                name: name!("Version"),
                method: Methods::Method0(|_, answer| {
                    answer.set_str1c(env!("CARGO_PKG_VERSION"))?;
                    Ok(())
                }),
            },
            MethodInfo {
                name: name!("Echo"),
                method: Methods::Method1(|_, title, answer| {
                    answer.set_str1c(title.get_str1c()?)?;
                    Ok(())
                }),
            },
        ];
        METHODS
    }
}

#[no_mangle]
pub extern "C" fn GetClassNames() -> *const u16 { CLASS.as_ptr() }

/// # Safety
/// Native API supplies a terminated UTF-16 name and an empty, writable object slot.
#[no_mangle]
pub unsafe extern "C" fn GetClassObject(class: *const u16, object: *mut *mut c_void) -> c_long {
    if class.is_null() || object.is_null() || !(*object).is_null() || CStr1C::from_ptr(class) != CLASS {
        return 0;
    }
    create_component(object, PlanDates)
}

/// # Safety
/// Only the owner of a live instance from GetClassObject may destroy it, once.
#[no_mangle]
pub unsafe extern "C" fn DestroyObject(object: *mut *mut c_void) -> c_long {
    if object.is_null() || (*object).is_null() { return -1; }
    destroy_component(object)
}

#[no_mangle]
pub extern "C" fn SetPlatformCapabilities(_capabilities: c_int) -> c_int { 3 }

#[no_mangle]
pub extern "C" fn GetAttachType() -> AttachType { AttachType::Any }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inclusive_finish_and_completed() {
        assert_eq!(late_days(9, 4, 14, false), Ok(2));
        assert_eq!(late_days(9, 4, 14, true), Ok(0));
        assert_eq!(late_days(11, 5, 14, false), Ok(0));
        assert_eq!(late_days(14, 1, 14, false), Ok(0));
    }
    #[test]
    fn dates_outside_month_and_overflow() {
        for (start, days, today) in [(0, 1, 1), (31, 2, 1), (1, 0, 2), (1, 1, 32),
            (i32::MIN, 1, 1), (2, i32::MAX, 1)] {
            assert!(late_days(start, days, today, false).is_err());
        }
    }
    #[test]
    fn create_and_destroy() {
        unsafe {
            let mut slot = std::ptr::null_mut();
            assert_eq!(GetClassObject(name!("Unknown").as_ptr(), &mut slot), 0);
            for _ in 0..100 {
                assert_eq!(GetClassObject(GetClassNames(), &mut slot), 1);
                assert!(!slot.is_null());
                assert_eq!(DestroyObject(&mut slot), 0);
                assert!(slot.is_null());
            }
        }
    }
}
