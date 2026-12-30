//! An editable field, the original caret and the exact range we expect to
//! have inserted. A window handle or clipboard owner alone proves none of it.
// On a Mac this app is only built to be tested, and nothing there reads a field.
#![cfg_attr(
    not(any(windows, target_os = "linux")),
    allow(dead_code, unused_imports)
)]

use super::{front, paste_checked, Target};

#[cfg(target_os = "linux")]
mod linux;
#[cfg(windows)]
use super::super::windows_paste::Field;
#[cfg(target_os = "linux")]
pub(super) use linux::active_app;
#[cfg(target_os = "linux")]
use linux::Field;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Position {
    pub length: i32,
    pub caret: i32,
    pub selection: Option<(i32, i32)>,
}

struct Range {
    length: i32,
    start: i32,
    end: i32,
}

impl Range {
    fn new(before: Position, added: i32) -> Option<Self> {
        if added <= 0 || before.selection.is_some() || !(0..=before.length).contains(&before.caret)
        {
            return None;
        }
        Some(Self {
            length: before.length.checked_add(added)?,
            start: before.caret,
            end: before.caret.checked_add(added)?,
        })
    }

    fn matches(&self, now: Position, selected: bool) -> bool {
        now.length == self.length
            && if selected {
                now.selection == Some((self.start, self.end))
            } else {
                now.selection.is_none() && now.caret == self.end
            }
    }
}

pub(crate) struct Receipt {
    target: Target,
    #[cfg(any(windows, target_os = "linux"))]
    field: Field,
    range: Range,
}

impl Receipt {
    #[cfg(all(test, target_os = "linux"))]
    pub(crate) fn test_field_has(target: &Target, expected: &str) -> bool {
        let Some(field) = Field::focused(target) else {
            return false;
        };
        let Some(length) = Field::units(expected) else {
            return false;
        };
        field
            .position()
            .is_some_and(|p| p.length == length && p.selection.is_none())
            && (length == 0 || field.matches(0, length, expected))
    }

    #[cfg(any(windows, target_os = "linux"))]
    pub fn before(target: &Target, words: &str) -> Option<Self> {
        if front().as_ref() != Some(target) {
            return None;
        }
        let field = Field::focused(target)?;
        let range = Range::new(field.position()?, Field::units(words)?)?;
        Some(Self {
            target: target.clone(),
            field,
            range,
        })
    }

    #[cfg(any(windows, target_os = "linux"))]
    fn unchanged(&self, words: &str, selected: bool) -> bool {
        front().as_ref() == Some(&self.target)
            && self
                .field
                .position()
                .is_some_and(|p| self.range.matches(p, selected))
            && self.field.matches(self.range.start, self.range.end, words)
    }

    #[cfg(any(windows, target_os = "linux"))]
    pub fn replace(&self, original: &str, replacement: &str) -> bool {
        replace_checked(
            replacement,
            |selected| self.unchanged(original, selected),
            || self.field.select(self.range.start, self.range.end),
            || self.field.unselect(self.range.end),
            |check| paste_checked(replacement, &self.target, check).is_ok(),
        )
    }

    #[cfg(not(any(windows, target_os = "linux")))]
    pub fn before(_: &Target, _: &str) -> Option<Self> {
        None
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    pub fn replace(&self, _: &str, _: &str) -> bool {
        false
    }
}

// Only select after any previous paste has finished restoring the clipboard.
// Check again at the actual keystroke. A failed operation may collapse only
// the selection it made, and only while that same text is still selected.
#[cfg(any(test, windows, target_os = "linux"))]
fn replace_checked(
    replacement: &str,
    unchanged: impl Fn(bool) -> bool,
    select: impl Fn() -> bool,
    undo_selection: impl FnOnce(),
    paste: impl FnOnce(&dyn Fn() -> bool) -> bool,
) -> bool {
    if replacement.trim().is_empty() || !unchanged(false) {
        return false;
    }
    let selected = std::cell::Cell::new(false);
    let sent = paste(&|| {
        if !selected.get() {
            if !unchanged(false) || !select() {
                return false;
            }
            selected.set(true);
        }
        unchanged(true)
    });
    if !sent && selected.get() && unchanged(true) {
        undo_selection();
    }
    sent
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn the_caret_and_then_the_exact_selection_must_match() {
        let before = Position {
            length: 10,
            caret: 3,
            selection: None,
        };
        let range = Range::new(before, 4).unwrap();
        let now = Position {
            length: 14,
            caret: 7,
            selection: None,
        };
        assert!(range.matches(now, false));
        assert!(!range.matches(now, true));
        assert!(!range.matches(Position { caret: 8, ..now }, false));
        assert!(!range.matches(Position { length: 15, ..now }, false));
        assert!(!range.matches(
            Position {
                selection: Some((2, 7)),
                ..now
            },
            true
        ));
        assert!(range.matches(
            Position {
                selection: Some((3, 7)),
                ..now
            },
            true
        ));
        assert!(Range::new(
            Position {
                selection: Some((3, 4)),
                ..before
            },
            4
        )
        .is_none());
        assert!(Range::new(before, i32::MAX).is_none());
    }

    #[test]
    fn only_a_verified_selection_can_be_replaced_and_only_once() {
        use std::cell::Cell;
        // A field may change before the command, while a previous paste
        // settles, after selection, or while the modifier is held.
        for change_at in 0..=4 {
            let checks = Cell::new(0);
            let selected = Cell::new(false);
            let sent = Cell::new(0);
            let replaced = replace_checked(
                "one",
                |selection| {
                    let before = checks.get();
                    checks.set(before + 1);
                    before < change_at && selection == selected.get()
                },
                || !selected.replace(true),
                || panic!("never disturb a changed field"),
                |ready| {
                    if !ready() || !ready() {
                        return false;
                    }
                    sent.set(sent.get() + 1);
                    true
                },
            );
            assert_eq!(sent.get(), if change_at == 4 { 1 } else { 0 });
            assert_eq!(replaced, change_at == 4);
        }
        let reset = Cell::new(false);
        assert!(!replace_checked(
            "one",
            |_| true,
            || true,
            || reset.set(true),
            |ready| {
                assert!(ready());
                false
            }
        ));
        assert!(reset.get());
        assert!(!replace_checked(
            " ",
            |_| panic!(),
            || panic!(),
            || panic!(),
            |_| panic!()
        ));
    }

    /// The test display contains one empty, focused, accessible plain entry.
    /// No session or clipboard belonging to a person is allowed here.
    #[cfg(target_os = "linux")]
    #[test]
    #[ignore = "needs a private X display, clipboard and AT-SPI test entry"]
    fn correct_an_insertion_in_an_isolated_field() {
        assert_eq!(std::env::var("RAMBLE_TEST_EMPTY_ENTRY").as_deref(), Ok("1"));
        let target = front().expect("private display focus");
        let field = Field::focused(&target).expect("accessible test field");
        assert!(field
            .position()
            .is_some_and(|p| p.length == 0 && p.caret == 0));
        let original = "שלום";
        let receipt = Receipt::before(&target, original).unwrap();
        super::super::insert(original, Some(target.clone())).unwrap();
        let wait_until = |ready: &dyn Fn() -> bool| {
            let start = std::time::Instant::now();
            while !ready() {
                assert!(start.elapsed().as_secs() < 3);
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
        };
        wait_until(&|| receipt.unchanged(original, false));
        // A different four-letter insertion has the same length and caret.
        assert!(!receipt.replace("שלומ", "test"));
        assert!(receipt.replace(original, "test"));
        wait_until(&|| field.matches(0, 4, "test"));
        assert!(!receipt.replace(original, "next"));
        assert!(field.matches(0, 4, "test"));
    }
}
