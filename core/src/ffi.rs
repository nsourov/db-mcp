use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;
use std::sync::{Arc, OnceLock};

use serde_json::{Value, json};
use tokio::runtime::Runtime;

use crate::state::{self, AppState};
use crate::{api, mcp};

struct Core {
    rt: Runtime,
    state: Arc<AppState>,
}

static CORE: OnceLock<Core> = OnceLock::new();

pub type EventCallback = extern "C" fn(*const c_char);

fn into_c(s: String) -> *mut c_char {
    CString::new(s.replace('\0', ""))
        .unwrap_or_default()
        .into_raw()
}

unsafe fn from_c(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// # Safety
/// `data_dir` must be a valid C string. Returns null on success or an error message to free with `dbmcp_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dbmcp_start(
    data_dir: *const c_char,
    callback: EventCallback,
) -> *mut c_char {
    if CORE.get().is_some() {
        return std::ptr::null_mut();
    }
    let dir = PathBuf::from(unsafe { from_c(data_dir) });
    let rt = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(rt) => rt,
        Err(e) => return into_c(e.to_string()),
    };
    let notify: state::Notify = Box::new(move |event: &str| {
        if let Ok(c) = CString::new(event) {
            callback(c.as_ptr());
        }
    });
    let state = match AppState::new(dir, rt.handle().clone(), notify) {
        Ok(s) => Arc::new(s),
        Err(e) => return into_c(e),
    };
    rt.spawn(mcp::serve(state.clone()));
    let _ = CORE.set(Core { rt, state });
    std::ptr::null_mut()
}

/// # Safety
/// `method` and `args_json` must be valid C strings. The result must be freed with `dbmcp_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dbmcp_call(
    method: *const c_char,
    args_json: *const c_char,
) -> *mut c_char {
    let method = unsafe { from_c(method) };
    let raw = unsafe { from_c(args_json) };
    let result = match CORE.get() {
        None => Err("Core is not started".to_string()),
        Some(core) => {
            let args = if raw.trim().is_empty() {
                Value::Null
            } else {
                serde_json::from_str(&raw).unwrap_or(Value::Null)
            };
            api::dispatch(&core.state, core.rt.handle(), &method, args)
        }
    };
    let out = match result {
        Ok(v) => json!({ "ok": v }),
        Err(e) => json!({ "error": e }),
    };
    into_c(out.to_string())
}

/// # Safety
/// `s` must come from `dbmcp_call` or `dbmcp_start`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dbmcp_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}
