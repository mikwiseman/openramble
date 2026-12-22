//! The person's other devices: `ramble_sync::Circle`, spoken to in JSON.
//!
//! Kotlin tells it what happened and carries out what comes back. The network
//! is `system/Nearby.kt`. Nothing here opens anything.

use std::sync::Mutex;

use jni::objects::{JClass, JString};
use jni::sys::{jlong, jstring};
use jni::JNIEnv;
use ramble_sync::Circle;

use crate::{throw_runtime, to_jstring};

/// A book that cannot be read is an empty one: the person adds the device again.
fn open(book: &str, name: &str) -> Circle {
    let book = serde_json::from_str(book).unwrap_or_default();
    Circle::new(book, name, "android")
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeDevicesOpen(
    mut env: JNIEnv,
    _class: JClass,
    book: JString,
    name: JString,
) -> jlong {
    let (Ok(book), Ok(name)) = (
        env.get_string(&book).map(String::from),
        env.get_string(&name).map(String::from),
    ) else {
        throw_runtime(&mut env, "invalid devices");
        return 0;
    };
    Box::into_raw(Box::new(Mutex::new(open(&book, &name)))) as jlong
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeDevicesTell(
    mut env: JNIEnv,
    _class: JClass,
    handle: jlong,
    event: JString,
    here: JString,
) -> jstring {
    let (Ok(event), Ok(here)) = (
        env.get_string(&event).map(String::from),
        env.get_string(&here).map(String::from),
    ) else {
        throw_runtime(&mut env, "invalid event");
        return std::ptr::null_mut();
    };
    if handle == 0 {
        throw_runtime(&mut env, "no devices");
        return std::ptr::null_mut();
    }
    let circle = unsafe { &*(handle as *const Mutex<Circle>) };
    let mut circle = circle.lock().unwrap_or_else(|e| e.into_inner());
    let told = circle.tell(&event, &here, &mut |bytes| {
        getrandom::fill(bytes).expect("the system always has randomness");
    });
    match told {
        Ok(answer) => to_jstring(&mut env, &answer),
        // Never what was in it: a word of the person could be.
        Err(_) => {
            throw_runtime(&mut env, "unreadable event");
            std::ptr::null_mut()
        }
    }
}

#[no_mangle]
pub extern "system" fn Java_com_waiwai_openramble_engine_NativeBridge_nativeDevicesClose(
    _env: JNIEnv,
    _class: JClass,
    handle: jlong,
) {
    if handle != 0 {
        drop(unsafe { Box::from_raw(handle as *mut Mutex<Circle>) });
    }
}
