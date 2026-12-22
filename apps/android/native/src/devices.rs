//! The person's other devices: `ramble_sync::Circle`, spoken to in JSON.
//!
//! Kotlin tells it what happened and carries out what comes back. The network
//! is `system/Nearby.kt`. Nothing here opens anything.

use std::sync::Mutex;

use jni::objects::{JClass, JString};
use jni::sys::{jlong, jstring};
use jni::JNIEnv;
use ramble_history::stats::RambleStats;
use ramble_sync::{Book, Circle, Effect, Event, Here, View};
use serde::Serialize;

use crate::{throw_runtime, to_jstring};

#[derive(Serialize)]
struct Answer<'a> {
    effects: Vec<Effect>,
    view: View,
    /// The numbers of all other devices together.
    others: RambleStats,
    /// What to keep, when it is different.
    #[serde(skip_serializing_if = "Option::is_none")]
    book: Option<&'a Book>,
}

/// A book that cannot be read is an empty one: the person adds the device again.
fn open(book: &str, name: &str) -> Circle {
    let book = serde_json::from_str(book).unwrap_or_default();
    Circle::new(book, name, "android")
}

fn answer(circle: &mut Circle, event: &str, here: &str) -> serde_json::Result<String> {
    let event: Event = serde_json::from_str(event)?;
    let here: Here = serde_json::from_str(here)?;
    let effects = circle.on(event, &here, &mut |bytes| {
        getrandom::fill(bytes).expect("the system always has randomness");
    });
    let saves = effects.contains(&Effect::Save);
    serde_json::to_string(&Answer {
        effects,
        view: circle.view(),
        others: circle.numbers(&RambleStats::default()),
        book: saves.then(|| circle.book()),
    })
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
    match answer(&mut circle, &event, &here) {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_person_adds_a_device_in_the_words_kotlin_uses() {
        let mut circle = open("not a book", "Pixel");
        let here = r#"{"words":[{"spoken":"anna","written":"Anna"}],"snippets":[],
            "numbers":{"total_words":5,"total_speaking_seconds":1.0,"total_takes":1,"daily_activity":[]},
            "now":1}"#;
        let told = answer(&mut circle, r#"{"t":"adding","adding":true}"#, here).unwrap();
        let told: serde_json::Value = serde_json::from_str(&told).unwrap();
        let effects = told["effects"].as_array().unwrap();
        let kinds: Vec<_> = effects.iter().map(|one| &one["t"]).collect();
        assert_eq!(kinds, ["open", "save", "announce", "show"]);
        assert_eq!(told["effects"][2]["text"]["n"], "Pixel");
        assert_eq!(told["view"]["adding"], true);
        assert_eq!(told["others"]["total_words"], 0);
        assert_eq!(told["book"]["me"].as_str().unwrap().len(), 32);
        assert!(answer(&mut circle, r#"{"t":"unheard of"}"#, here).is_err());
    }
}
