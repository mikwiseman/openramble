#[cfg(windows)]
#[test]
fn the_native_clipboard_keeps_the_users_item_and_excludes_dictated_text() {
    use arboard::{Clipboard, ImageData};
    use clipboard_win::{formats::RawData, get_clipboard, is_format_avail, register_format};
    use openramble_desktop_lib::adapters::inject::{insert, RESTORE_DELAY};
    use std::{borrow::Cow, thread, time::Duration};

    let exclusion = |text| {
        assert_eq!(clipboard_win::get_clipboard_string().unwrap(), text);
        let excluded = register_format("ExcludeClipboardContentFromMonitorProcessing").unwrap();
        assert!(is_format_avail(excluded.get()));
        for name in ["CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"] {
            let format = register_format(name).unwrap();
            let raw: Vec<u8> = get_clipboard(RawData(format.get())).unwrap();
            assert_eq!(raw.get(..4), Some(&[0_u8; 4][..]));
        }
    };
    let restored = || thread::sleep(RESTORE_DELAY + Duration::from_millis(350));
    let mut clipboard = Clipboard::new().unwrap();
    clipboard.set_text("original clipboard").unwrap();
    insert("first dictated words").unwrap();
    exclusion("first dictated words");
    insert("second dictated words").unwrap();
    exclusion("second dictated words");
    restored();
    assert_eq!(clipboard.get_text().unwrap(), "original clipboard");

    insert("same words copied explicitly").unwrap();
    clipboard.set_text("same words copied explicitly").unwrap();
    restored();
    assert_eq!(clipboard.get_text().unwrap(), "same words copied explicitly");

    let pixels = vec![27, 100, 143, 255, 56, 78, 89, 255];
    clipboard.set_image(ImageData { width: 2, height: 1, bytes: Cow::Borrowed(&pixels) }).unwrap();
    insert("dictated with an image copied").unwrap();
    exclusion("dictated with an image copied");
    restored();
    let image = clipboard.get_image().unwrap();
    assert_eq!((image.width, image.height), (2, 1));
    assert_eq!(&*image.bytes, pixels.as_slice());
    println!("Windows exclusion markers, overlapping restore, same-text user copy and image restoration passed.");
    clipboard.clear().unwrap();
}
