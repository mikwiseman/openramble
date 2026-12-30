//! OpenRamble on Windows and Linux.
//!
//! The shell. Every rule it follows comes from the `ramble-*` crates that the
//! macOS app will share; what lives here is the wiring to one platform's
//! microphone, keyboard and clipboard.

pub mod adapters;
pub mod appearance;
pub mod cafe;
pub mod commands;
pub mod devices;
pub mod dictation;
pub mod engine_use;
pub mod l10n;
pub mod meetings;
pub mod microphones;
pub mod on_disk;
pub mod ordinary;
pub mod preferences;
pub mod roadmap;
pub mod runner;
pub mod said;
pub mod session;
pub mod stream;
pub mod take;
pub mod tray;
pub mod tray_menu;
pub mod turns;
pub mod unfinished;
pub mod voice_game;
pub mod voice_lock;

use adapters::block_window;
#[cfg(target_os = "linux")]
use adapters::hotkey::Hotkey;
use adapters::hotkey::{HotkeyStore, HotkeyTracker};
#[cfg(target_os = "linux")]
use adapters::linux_session::{DisplayServer, HotkeyCapability};
use dictation::Dictation;
use ramble_core::hotkey::Action;
use runner::Runner;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use take::TakeBlock;
use tauri::tray::TrayIconBuilder;
use tauri::{Emitter, Manager};
use turns::{Line, Turns};
use voice_game::VoiceGame;

/// The window that has the keyboard when the dictation key goes down.
///
/// A key waits behind a microphone that is slow to open or to close. After a
/// second the window in front may be another one than the person pressed it in,
/// and a press must not authorize a paste into that.
fn target_of_press(at: Instant) -> Option<adapters::inject::Target> {
    let is_now = at.elapsed() < std::time::Duration::from_secs(1);
    is_now.then(adapters::inject::target).flatten()
}

/// Listen for the dictation key and run a take for each gesture.
///
/// The platform listener owns a thread. Everything it decides comes from
/// [`HotkeyTracker`]; this closure only turns an action into a call.
fn spawn_hotkey_listener(
    app: tauri::AppHandle,
    runner: Arc<Runner>,
    hotkey_store: Arc<HotkeyStore>,
) {
    std::thread::spawn(move || {
        let origin = Instant::now();
        let mut bound = hotkey_store.current();
        #[cfg(target_os = "linux")]
        let is_the_desktops = bound == Hotkey::Desktop;
        let mut tracker = HotkeyTracker::new(bound);
        let window = app.clone();
        let key_event = move |key, pressed, at: Instant| {
            let wanted = hotkey_store.current();
            if wanted != bound {
                bound = wanted;
                // The old key's release will never be seen again, so a take
                // it was holding ends here.
                if let Action::Release { after } = tracker.rebind(wanted) {
                    runner.key_up(after);
                }
            }
            tracker.set_hands_free(runner.is_hands_free());
            let elapsed = at.saturating_duration_since(origin);
            let action = if pressed {
                tracker.key_down(key, elapsed)
            } else {
                tracker.key_up(key, elapsed)
            };

            #[cfg(windows)]
            if bound == adapters::hotkey::Hotkey::RightAlt
                && matches!(
                    action,
                    Action::Press | Action::DoubleTap | Action::StopHandsFree
                )
            {
                adapters::windows_paste::keep_menu_closed();
            }

            match action {
                Action::Press | Action::DoubleTap => {
                    let target = target_of_press(at);
                    let hands_free = action == Action::DoubleTap;
                    runner.key_down(hands_free, target, at);
                    if hands_free && runner.needs_model() {
                        say_no_model(&window);
                    }
                }
                // `after` is what is left of the moment in which a second
                // press makes a tap hands-free. After a hold it is zero.
                Action::Release { after } => {
                    runner.key_up(after);
                    // A tap says nothing, so it is not answered either.
                    if after.is_zero() && runner.needs_model() {
                        say_no_model(&window);
                    }
                }
                Action::StopHandsFree => runner.stop_hands_free(target_of_press(at)),
                // The hold turned out to be a shortcut.
                Action::AbortShortcut => runner.shortcut(),
                Action::None => {}
            }
        };
        #[cfg(windows)]
        let result = adapters::windows_keyboard::listen(key_event);
        #[cfg(target_os = "linux")]
        let result = if is_the_desktops {
            listen_to_the_desktop(&app, key_event);
            return;
        } else {
            adapters::linux_keyboard::listen(key_event)
        };
        // The Mac has an app of its own; there this one is only built.
        #[cfg(not(any(windows, target_os = "linux")))]
        let result = {
            drop(key_event);
            Err::<(), _>(std::io::Error::from(std::io::ErrorKind::Unsupported))
        };

        if let Err(error) = result {
            // Almost always an X11 display the process cannot reach. Without a
            // word about it the app looks installed and simply never responds
            // to the key.
            eprintln!("The dictation key cannot be watched ({error:?}).");
            app.state::<commands::KeyWatch>()
                .stopped
                .store(true, Ordering::SeqCst);
            let _ = app.emit_to("main", "notices-changed", ());
            present_settings(&app);
        }
    });
}

/// On a Wayland desktop: its portal tells about the keys that the person chose.
#[cfg(target_os = "linux")]
fn listen_to_the_desktop(
    app: &tauri::AppHandle,
    mut on_key: impl FnMut(adapters::hotkey::Key, bool, Instant),
) {
    let words = app.state::<l10n::Words>();
    let title = || words.say("dictating.key", &[]);
    let on_change = |name: Option<&str>| {
        l10n::name_desktop_keys(name);
        let _ = app.emit("language", words.page());
        let hotkey = commands::dictation_hotkey(app.state());
        let _ = app.emit("hotkey-changed", hotkey);
        let _ = app.emit_to("main", "notices-changed", ());
        tray::speak(app);
    };
    let on_key = |pressed, at| on_key(Hotkey::Desktop.key(), pressed, at);
    adapters::linux_portal::listen(title, on_key, on_change);
}

/// Start the application.
pub fn run() {
    #[cfg(target_os = "linux")]
    {
        // XWayland cannot take WebKit's pictures from every graphics card, and
        // from none where there is no card: the window then stays empty. This way
        // they go through memory. WebKit reads it once, and so does nobody else yet.
        if adapters::linux_session::display_server() == DisplayServer::Wayland {
            std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1");
        }
        adapters::linux_x11::init_threads();
        // Under Wayland, through XWayland. A window of Wayland cannot stay above
        // the others or keep its hands off the keyboard, and the take block has
        // to do both: the words belong into the window underneath.
        gtk::gdk::set_allowed_backends("x11,*");
    }

    let (Some(dictation), Some(root)) = (Dictation::new(), dictation::support_root()) else {
        eprintln!("OpenRamble could not find a place to keep its files.");
        return;
    };
    if let Err(error) = on_disk::close_to_others(&root) {
        eprintln!("Other accounts of this computer can open the app's folder: {error}");
    }
    let dictation = Arc::new(dictation);
    // The language the app speaks: the person's choice, or the system's.
    let words = l10n::Words::open(&root);
    let meetings = Arc::new(meetings::MeetingService::open(
        &root,
        Arc::clone(&dictation),
        words.clone(),
    ));
    let hotkey_store = Arc::new(HotkeyStore::open(&root));
    #[cfg(target_os = "linux")]
    if adapters::linux_session::detect().hotkey == HotkeyCapability::Portal {
        adapters::linux_portal::open(&root);
        hotkey_store.leave_to_the_desktop();
    }
    let turns = Turns::default();

    let for_setup = Arc::clone(&dictation);
    let hotkey_for_setup = Arc::clone(&hotkey_store);
    let meetings_for_setup = Arc::clone(&meetings);
    let settings_requested = Arc::new(AtomicBool::new(false));
    let settings_on_setup = Arc::clone(&settings_requested);

    let context = tauri::generate_context!();
    #[cfg(windows)]
    let context = {
        let mut context = context;
        for window in &mut context.config_mut().app.windows {
            if window.label == "main" {
                window.center = true;
                window.prevent_overflow =
                    Some(tauri::utils::config::PreventOverflowConfig::Enable(true));
            }
        }
        context
    };

    tauri::Builder::default()
        // First, before anything else registers: a second copy must not get as
        // far as opening a microphone.
        //
        // Two instances of a tray application is not a cosmetic problem. Each
        // one watches the dictation key, so a single press starts two
        // recordings; each loads its own copy of the model, which is about
        // 1.5 GB between them; and both race to write the clipboard, so what
        // gets pasted is whichever finished last. Launching a second time now
        // surfaces the window of the copy already running, which is what a
        // person meant by launching it anyway.
        .plugin(tauri_plugin_single_instance::init(
            move |app, _argv, _cwd| {
                // A relaunch can arrive while the settings webview is being made.
                settings_requested.store(true, Ordering::Relaxed);
                if app.get_webview_window("main").is_some()
                    && settings_requested.swap(false, Ordering::Relaxed)
                {
                    present_settings(app);
                }
            },
        ))
        // Off by default. A dictation tool that installs itself into startup
        // without being asked is the kind of thing people uninstall.
        .plugin(tauri_plugin_autostart::init(
            tauri_plugin_autostart::MacosLauncher::LaunchAgent,
            None,
        ))
        .plugin(tauri_plugin_opener::init())
        // F5, Ctrl+R and "Reload" in the menu of the right button belong to the
        // web view, and it asks here before it loads anything.
        .plugin(
            tauri::plugin::Builder::<tauri::Wry>::new("reload")
                .on_navigation(|webview, _| {
                    let recorder = webview.try_state::<commands::LibraryRecorder>();
                    if recorder.is_some_and(|recorder| !recorder.lets_the_page_reload()) {
                        return false;
                    }
                    // A reload destroys the old page without its close handler.
                    // Queue Leave after any Begin the old page already sent.
                    if webview.label() == "main" {
                        if let Some(game) = webview.try_state::<Arc<VoiceGame>>() {
                            let game = Arc::clone(&game);
                            webview
                                .state::<Turns>()
                                .take(Line::Sound, move || game.leave());
                        }
                    }
                    true
                })
                .build(),
        )
        .manage(Arc::clone(&dictation))
        .manage(Arc::clone(&meetings))
        .manage(Arc::clone(&hotkey_store))
        .manage(words)
        .manage(commands::LibraryRecorder::default())
        .manage(commands::KeyWatch::default())
        .manage(appearance::Look::default())
        .manage(turns.clone())
        .invoke_handler(turns.in_place(tauri::generate_handler![
            commands::l10n,
            commands::library_record,
            commands::retry_dictation,
            commands::library_level,
            commands::set_language,
            commands::model_report,
            commands::dictation_hotkey,
            commands::set_dictation_hotkey,
            commands::ask_desktop,
            commands::session_notices,
            commands::put_notice_away,
            commands::microphone,
            commands::microphone_name,
            microphones::microphones,
            microphones::set_microphone,
            appearance::set_appearance,
            commands::open_microphone_settings,
            commands::preferences,
            commands::set_cover_history,
            commands::set_keep_dictations,
            commands::platform_surface,
            commands::quit,
            commands::open_new_versions,
            commands::set_solid_surfaces,
            commands::dictation_history,
            commands::copy_history_text,
            commands::delete_history_entry,
            commands::clear_history,
            commands::dictionary,
            commands::add_word,
            commands::remove_word,
            commands::start_at_login,
            commands::set_start_at_login,
            commands::voice_lock_status,
            commands::set_voice_lock_enabled,
            commands::reset_voice_lock,
            commands::start_voice_lock_teaching,
            commands::stop_voice_lock_teaching,
            commands::lesson_in_a_cafe,
            commands::forget_lesson,
            commands::voice_game_story,
            commands::start_voice_game,
            commands::voice_game_says,
            commands::voice_game_over_the_goose,
            commands::leave_voice_game,
            commands::meeting_status,
            commands::start_meeting,
            commands::stop_meeting,
            commands::list_meetings,
            commands::get_meeting_transcript,
            commands::transcribe_meeting,
            commands::make_recording_page,
            commands::save_picture,
            commands::delete_meeting,
            said::delete_said,
            said::undo_delete,
            said::rename_meeting,
            said::pause_meeting,
            said::resume_meeting,
            said::flag_meeting,
            said::meeting_level,
            commands::play_recording,
            commands::voice_of,
            commands::play_dictation,
            commands::fix_word,
            commands::is_ordinary_word,
            commands::pause_recording,
            commands::recording_loudness,
            commands::meetings_folder,
            commands::open_meetings_folder,
            commands::app_version,
            commands::install_model,
            commands::install_speaker_model,
            commands::install_second_model,
            commands::cancel_install,
            commands::take_block,
            commands::take_block_fits,
            commands::take_block_act,
            commands::take_block_copy,
            commands::take_block_later,
            commands::set_tone_profile,
            commands::set_media_auto_pause,
            commands::set_quieter_sound,
            commands::set_hebrew,
            commands::hebrew_action,
            commands::set_checks_words_twice,
            commands::set_cleans_other_voices,
            commands::set_window_size,
            commands::search_everything,
            commands::numbers,
            commands::devices,
            commands::set_adding_device,
            commands::add_device,
            commands::compare_device,
            commands::forget_device,
            commands::add_moment_flag,
            commands::get_moment_flags,
            commands::shape_ramble,
        ]))
        .setup(move |app| {
            // First: its page loads while the rest is made ready.
            let main = create_main(app.handle())?;
            // Here, because a second copy has left by now.
            for_setup.settle();
            // Before anything can listen.
            adapters::microphone::choose(for_setup.preferences().get().microphone);
            said::send_live_words(app.handle(), &for_setup);
            // Asked before the key is watched: nothing of this run is there.
            let left_behind = for_setup.left_behind();
            // First in the line, so every look at History comes after it.
            let (app_handle, dictation) = (app.handle().clone(), Arc::clone(&for_setup));
            turns.take(Line::Files, move || {
                dictation.settle_history();
                commands::go_on_with_dictations(&app_handle, &dictation, left_behind);
            });
            let (line, writer, for_writer) =
                (turns.clone(), Arc::clone(&for_setup), app.handle().clone());
            for_setup.write_with(move |landed| {
                let writer = Arc::clone(&writer);
                let app = for_writer.clone();
                line.take(Line::Files, move || {
                    match writer.write_landed_outcome(landed) {
                        dictation::LandedOutcome::Replaced => {
                            let _ = app.emit_to("main", "notices-changed", ());
                            tell_open_window(&app);
                        }
                        dictation::LandedOutcome::ReplaceFailed(take) => {
                            let _ = app.emit_to("main", "notices-changed", ());
                            if let Some(runner) = app.try_state::<Arc<Runner>>() {
                                runner.show_hebrew_retry(take);
                            }
                        }
                        dictation::LandedOutcome::Stored | dictation::LandedOutcome::Unchanged => {}
                    }
                });
            });
            // The desktop's light or dark style, read once here and then
            // followed by `appearance`.
            let theme = main.theme().ok();
            appearance::start(app.handle(), theme);

            // The take block, and the key that drives it. The window is made
            // before the key is watched, so the first take has somewhere to
            // be shown. If it cannot be made, dictation still works: the
            // words land as they did before there was a block.
            if let Err(error) = block_window::create(app.handle()) {
                eprintln!("The take block could not be created: {error}");
            }
            app.manage(tray::Tray::new(theme));
            app.manage(adapters::player::Player::default());
            let voice_game = VoiceGame::new(Arc::new(voice_game::DesktopGameBackend::new(
                app.handle().clone(),
                Arc::clone(&for_setup),
            )));
            let game_for_dictation = Arc::downgrade(&voice_game);
            for_setup.before_recording(move || {
                if let Some(game) = game_for_dictation.upgrade() {
                    game.halt(None);
                }
            });
            app.manage(voice_game);
            let for_block = app.handle().clone();
            let was_active = Arc::new(AtomicBool::new(false));
            let block = TakeBlock::new(move |block| {
                block_window::draw(&for_block, block);
                for_block.state::<tray::Tray>().show(&for_block, block);
                let phase = take::Phase::of(block);
                // The window shows the take live: its state, never its words.
                let _ = for_block.emit_to("main", "take-phase", phase);
                // The microphone would hear the recording that plays.
                let is_open = matches!(phase, take::Phase::Listening | take::Phase::HandsFree);
                if is_open {
                    for_block.state::<adapters::player::Player>().pause();
                }
                if block.leaves_the_model_in_doubt() {
                    doubt_the_model(for_block.clone());
                }
                let is_active = is_open || phase == take::Phase::Writing;
                let prev_active = was_active.swap(is_active, Ordering::Relaxed);
                if prev_active && !is_active {
                    // Once History has it, and never on the thread of the key.
                    let app = for_block.clone();
                    let turns = app.state::<Turns>().inner().clone();
                    turns.clone().take(Line::Files, move || {
                        tell_open_window(&app);
                        turns.take(Line::Devices, move || {
                            if let Some(devices) = app.try_state::<Arc<devices::Devices>>() {
                                devices.touched();
                            }
                        });
                    });
                }
            });
            let runner = Runner::new(Arc::clone(&for_setup), block, hotkey_for_setup.current());
            runner.write_beside();
            runner.look_after_a_press(adapters::inject::target_of_another_app);
            app.manage(Arc::clone(&runner));
            let (can_watch, has_hotkey) = hotkey_of_this_session();
            if can_watch {
                spawn_hotkey_listener(app.handle().clone(), runner, Arc::clone(&hotkey_for_setup));
            }

            let handle = app.handle().clone();
            let for_devices = app.handle().clone();
            let devices = devices::Devices::open(Arc::clone(&for_setup), &root, move || {
                let _ = for_devices.emit_to("main", "devices-changed", ());
            });
            app.manage(Arc::clone(&devices));
            std::thread::spawn(move || devices.tell(ramble_sync::Event::Start));
            // Recover any incomplete meeting left behind by an earlier crash so
            // zero frames are ever lost on SIGKILL/power loss.
            // Then every recording gets the words it still waits for. First in
            // the line, so no recording of this run is there yet.
            let (meetings, changed) = (
                Arc::clone(&meetings_for_setup),
                commands::meetings_changed(&handle),
            );
            turns.take(Line::Sound, move || {
                if !meetings.recover_incomplete().is_empty() {
                    changed();
                }
                meetings.transcribe_waiting(changed);
            });

            let menu = tray_menu::build(&handle)?;
            // One picture per state, never a template: the signs keep their
            // colour. Drawn first at rest, then whatever is true now.
            let tray = TrayIconBuilder::with_id(tray::ID)
                .icon(tray::picture(
                    tray::TrayState::Ready,
                    tray::picture_size(1.0),
                    tray::bar(theme),
                ))
                .menu(&menu)
                // The menu opens on a left click, and it holds the only route
                // to settings. On a platform where showing a window from a
                // background process is restricted, that route has to exist
                // more than one way.
                .show_menu_on_left_click(true)
                .on_menu_event(|app, event| tray_menu::clicked(app, event.id().as_ref()))
                .build(&handle);
            // Without its icon the app still dictates: the window says so by
            // being there, and closing it is then the way to quit.
            if let Err(error) = &tray {
                eprintln!("The tray icon could not be created: {error}");
                settings_on_setup.store(true, Ordering::Relaxed);
            }
            tray::refresh(&handle);
            // A fresh install needs the model download. Wayland sessions
            // without a global hotkey need to be told how to get one.
            if show_settings_on_launch(
                settings_on_setup.swap(false, Ordering::Relaxed),
                has_hotkey,
                for_setup.model_is_ready(),
            ) {
                present_settings(&handle);
            }
            Ok(())
        })
        .on_window_event(|window, event| match event {
            // Closing the settings window hides it. This is a tray application;
            // quitting is done from the tray, and a stray window close must not
            // take dictation away with it.
            tauri::WindowEvent::CloseRequested { api, .. } => {
                api.prevent_close();
                // Its page lives on, and says "Paused" to whoever comes back.
                // Not on this thread: a sound system may take its time.
                if window.label() == "main" {
                    let game = window.app_handle().try_state::<Arc<VoiceGame>>();
                    if let Some(game) = game.map(|game| Arc::clone(&game)) {
                        window
                            .state::<Turns>()
                            .take(Line::Sound, move || game.halt(None));
                    }
                }
                if window.app_handle().tray_by_id(tray::ID).is_none() {
                    return keep_and_quit(window.app_handle());
                }
                let _ = window.app_handle().emit_to("main", "window-hidden", ());
                let _ = window.hide();
                MAIN_IS_OPEN.store(false, Ordering::Relaxed);
            }
            tauri::WindowEvent::Focused(focused) if window.label() == "main" => {
                let _ = window
                    .app_handle()
                    .emit_to("main", "window-focus", *focused);
                // Whoever comes back may have plugged one in meanwhile.
                if *focused {
                    tray_menu::look_for_microphones(window.app_handle());
                }
                #[cfg(target_os = "linux")]
                if *focused {
                    // X11 window decorations count against the desktop work area.
                    // The frame is available once the window has been shown.
                    if let (Ok(Some(monitor)), Ok(size), Ok(false)) = (
                        window.current_monitor(),
                        window.outer_size(),
                        window.is_maximized(),
                    ) {
                        let area = monitor.work_area();
                        if size.width > area.size.width || size.height > area.size.height {
                            let _ = window.maximize();
                        }
                    }
                }
            }
            // Light became dark or back: the window's ground follows the page,
            // and the taskbar or panel may have turned with it.
            tauri::WindowEvent::ThemeChanged(theme) => {
                appearance::changed(window.app_handle(), window.label(), *theme);
            }
            _ => {}
        })
        .build(context)
        .expect("the application could not start")
        .run(move |app, event| {
            // Also when the session ends and nobody pressed Quit.
            if let tauri::RunEvent::Exit = event {
                keep_everything(app, Duration::from_secs(2));
            }
        });
}

/// True on Windows 11 (OS build 22000 and newer), false elsewhere.
pub fn is_windows_11() -> bool {
    #[cfg(target_os = "windows")]
    {
        use winreg::enums::HKEY_LOCAL_MACHINE;
        use winreg::RegKey;
        let hklm = RegKey::predef(HKEY_LOCAL_MACHINE);
        let build = hklm
            .open_subkey(r"SOFTWARE\Microsoft\Windows NT\CurrentVersion")
            .ok()
            .and_then(|key| key.get_value::<String, _>("CurrentBuildNumber").ok())
            .and_then(|s| s.parse::<u32>().ok())
            .unwrap_or(0);
        build >= 22_000
    }
    #[cfg(not(target_os = "windows"))]
    {
        false
    }
}

/// Whether Windows "Transparency effects" is turned on in Personalization settings.
pub fn windows_transparency_enabled() -> bool {
    #[cfg(target_os = "windows")]
    {
        use winreg::enums::HKEY_CURRENT_USER;
        use winreg::RegKey;
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        hkcu.open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
            .ok()
            .and_then(|key| key.get_value::<u32, _>("EnableTransparency").ok())
            .map(|v| v != 0)
            .unwrap_or(true)
    }
    #[cfg(not(target_os = "windows"))]
    {
        false
    }
}

/// The main window, hidden, as tauri.conf.json describes it.
///
/// One thing the file cannot know: Windows 11 puts its own material behind the
/// page only in a window made transparent from the start. In any other the
/// ground is black, and so is the page's text on it.
fn create_main(app: &tauri::AppHandle) -> tauri::Result<tauri::WebviewWindow> {
    let described = &app.config().app.windows[0];
    tauri::WebviewWindowBuilder::from_config(app, described)?
        .transparent(is_windows_11())
        .build()
}

/// Apply the platform material to the main window:
/// - Windows 11 (with transparency on and "Solid surfaces" off): Mica base with transparent webview.
/// - Windows 10, Linux, macOS, or solid mode: opaque `page` ground, never compositor blur on Linux.
pub fn apply_surface(
    window: &tauri::WebviewWindow,
    theme: Option<tauri::Theme>,
    solid_surfaces: bool,
) {
    #[cfg(target_os = "windows")]
    {
        use tauri::window::{Effect, EffectsBuilder};
        if is_windows_11() && windows_transparency_enabled() && !solid_surfaces {
            let _ = window.set_background_color(Some(tauri::window::Color(0, 0, 0, 0)));
            let _ = window.set_effects(EffectsBuilder::new().effects(vec![Effect::Mica]).build());
            return;
        }
        let _ = window.set_effects(None);
    }
    let _ = solid_surfaces;
    paint_ground(window, theme);
}

/// Paint the window in the page's own colour.
fn paint_ground(window: &tauri::WebviewWindow, theme: Option<tauri::Theme>) {
    let ground = match theme {
        Some(tauri::Theme::Dark) => tauri::window::Color(0x0F, 0x10, 0x13, 0xFF),
        _ => tauri::window::Color(0xEE, 0xF0, 0xF4, 0xFF),
    };
    let _ = window.set_background_color(Some(ground));
}

/// Whether the main window is shown. Asking the window itself would wait for
/// its thread, and the microphone's level asks fifteen times a second.
static MAIN_IS_OPEN: AtomicBool = AtomicBool::new(false);

pub(crate) fn main_is_open() -> bool {
    MAIN_IS_OPEN.load(Ordering::Relaxed)
}

/// Bring the settings window in front of the person.
///
/// Three steps, not one. A window can be hidden, minimised, or merely behind
/// something, and Windows in particular treats those as separate states — asking
/// only for `show` leaves a minimised window minimised, which looks exactly like
/// a menu item that does nothing.
///
/// Failures are reported rather than discarded. This is the only way to reach
/// settings, so if it cannot be done the person needs to know that rather than
/// clicking a dead menu item twice and giving up.
pub(crate) fn present_settings(app: &tauri::AppHandle) {
    let Some(window) = app.get_webview_window("main") else {
        eprintln!("The settings window is missing and cannot be shown.");
        return;
    };
    let _ = app.emit_to("main", "window-shown", ());
    if let Err(error) = window
        .unminimize()
        .and_then(|()| window.show())
        .and_then(|()| window.set_focus())
    {
        eprintln!("The settings window could not be shown: {error}");
        return;
    }
    MAIN_IS_OPEN.store(true, Ordering::Relaxed);
}

/// Somebody spoke and no word came. Every byte of the model is read once,
/// aside. When all are right nobody hears of it. When one is wrong the window
/// says so and offers the download, after which everything without words gets
/// one more try.
fn doubt_the_model(app: tauri::AppHandle) {
    std::thread::spawn(move || {
        let dictation = Arc::clone(&app.state::<Arc<Dictation>>());
        if dictation.model_is_ready() && !dictation.active_model_is_whole() {
            let _ = app.emit("model-finished", ());
            tray::refresh(&app);
        }
    });
}

/// One more dictation is in History. A page that is told reads all of it, so a
/// window that nobody sees is not told: it reads History when it is shown.
fn tell_open_window(app: &tauri::AppHandle) {
    let main_app = app.clone();
    let _ = app.run_on_main_thread(move || {
        let window = main_app.get_webview_window("main");
        if window.is_some_and(|window| window.is_visible().unwrap_or(true)) {
            let _ = main_app.emit_to("main", "history-changed", ());
            // The sound system is asked which microphone it is.
            tauri::async_runtime::spawn_blocking(move || {
                let status =
                    commands::current_voice_lock_status(&main_app.state::<Arc<Dictation>>());
                let _ = main_app.emit_to("main", "voice-lock-changed", status);
            });
        }
    });
}

/// A menu cannot say why something failed, so the window does.
pub(crate) fn say_in_window(app: &tauri::AppHandle, problem: l10n::Line) {
    present_settings(app);
    let _ = app.emit_to("main", "tray-problem", problem);
}

/// The dictation key was used and there is no speech model to hear with. The
/// window that opens at the start may have been closed long ago, and a key
/// that does nothing looks broken.
fn say_no_model(app: &tauri::AppHandle) {
    let missing = commands::model_report(app.state()).detail;
    say_in_window(app, missing.unwrap_or(l10n::Line::new("voice.missing")));
}

/// Leave. Not on the thread of the windows: what is still being done may need
/// it.
pub(crate) fn keep_and_quit(app: &tauri::AppHandle) {
    let app = app.clone();
    std::thread::spawn(move || {
        keep_everything(&app, Duration::from_secs(10));
        app.exit(0);
    });
}

/// Do what was asked for, and keep what is being said. What is stuck is left
/// after `patience`: a sound system may never answer, and then neither the
/// words nor the person who quits wait for it.
fn keep_everything(app: &tauri::AppHandle, patience: Duration) {
    // Nobody waits for it: a sound system may never answer.
    if let Some(game) = app.try_state::<Arc<VoiceGame>>() {
        let game = Arc::clone(&game);
        std::thread::spawn(move || game.leave());
    }
    let (turns, dictation) = (app.state::<Turns>(), app.state::<Arc<Dictation>>());
    let nothing_is_stuck = turns.finish(patience);
    let keepers: [fn(&tauri::AppHandle); 3] = [
        |app| app.state::<Arc<Runner>>().keep_running_take(),
        |app| {
            let dictation = app.state::<Arc<Dictation>>();
            app.state::<commands::LibraryRecorder>().keep(&dictation);
        },
        |app| app.state::<Arc<meetings::MeetingService>>().shutdown(),
    ];
    turns::side_by_side(
        patience,
        keepers.map(|keep| {
            let app = app.clone();
            Box::new(move || keep(&app)) as turns::Work
        }),
    );
    // The words that landed while the running take was waited for.
    if nothing_is_stuck {
        turns.finish(patience);
    }
    // Explicitly, before Tauri tears the process down: ggml aborts at exit()
    // with a model still loaded.
    dictation.shutdown();
}

/// Whether the key can be watched here, and whether there is one already: a
/// Wayland desktop has to ask the person first.
fn hotkey_of_this_session() -> (bool, bool) {
    #[cfg(target_os = "linux")]
    match adapters::linux_session::detect().hotkey {
        HotkeyCapability::Unavailable => return (false, false),
        HotkeyCapability::Portal => return (true, adapters::linux_portal::has_keys()),
        _ => {}
    }
    (true, true)
}

fn show_settings_on_launch(requested: bool, watch_hotkey: bool, model_ready: bool) -> bool {
    requested || !watch_hotkey || !model_ready
}

#[cfg(test)]
mod tests {
    use super::show_settings_on_launch;

    #[test]
    fn fresh_install_shows_setup_even_when_the_hotkey_works() {
        assert!(show_settings_on_launch(false, true, false));
    }

    #[test]
    fn usable_install_starts_in_the_tray_unless_relaunched() {
        assert!(!show_settings_on_launch(false, true, true));
        assert!(show_settings_on_launch(true, true, true));
    }

    #[test]
    fn sessions_without_a_hotkey_always_show_settings() {
        assert!(show_settings_on_launch(false, false, true));
        assert!(show_settings_on_launch(false, false, false));
    }
}
