// Acreetion Experience — the GTK4 front-end of AcreetionOS Server.
//
// Two modes, one binary:
//   --install-watch   live ISO installer screen: a full-window log viewer fed
//                     from the unattended installer's journal
//   --onboarding      first boot of the installed system: the Fedora-style
//                     initial setup (credentials, passwords, hostname,
//                     timezone, keep-GUI/strip)
//
// Everything here used to be bash + whiptail scripts. The logic is the same:
// read /root/.credentials.txt, chpasswd, hostnamectl, timedatectl, write
// /etc/acreetionos-firstboot-done. The user-facing part is native GTK now.
//
// Run as root — it is started by the installer getty / firstboot service,
// which already have root.

use std::cell::Cell;
use std::io::{BufRead, BufReader, Write};
use std::process::{Command, Stdio};
use std::rc::Rc;
use std::sync::mpsc;
use std::time::Duration;

use gtk4 as gtk;
use gtk::prelude::*;
use gtk::{
    Application, ApplicationWindow, Box as GtkBox, Button, CheckButton, Entry, Grid, Label,
    Orientation, ScrolledWindow, Stack, TextView,
};

const APP_ID: &str = "org.acreetionos.Experience";
const CREDS_FILE: &str = "/root/.credentials.txt";
const MARKER: &str = "/etc/acreetionos-firstboot-done";
const INSTALLER_UNIT: &str = "acreetionos-server-installer.service";
/// Look at the credentials table the server-config chroot step wrote:
///   root / admin / dbadmin / webadmin / ops / backup, in that order.
const ACCOUNTS: [&str; 6] = ["root", "admin", "dbadmin", "webadmin", "ops", "backup"];

// --- small OS helpers (no shell, arguments passed straight to exec) -----------

fn cmd_stdout(program: &str, args: &[&str]) -> Option<String> {
    Command::new(program)
        .args(args)
        .stderr(Stdio::null())
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
}

fn run_ok(program: &str, args: &[&str]) -> bool {
    Command::new(program)
        .args(args)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

/// chpasswd, via stdin — the password must never show up in argv where ps can
/// see it.
fn set_password(user: &str, pw: &str) -> bool {
    match Command::new("chpasswd")
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(mut child) => {
            if let Some(mut stdin) = child.stdin.take() {
                let _ = writeln!(stdin, "{}:{}", user, pw);
            }
            child.wait().map(|s| s.success()).unwrap_or(false)
        }
        Err(_) => false,
    }
}

/// Keep /root/.credentials.txt the single source of truth after onboarding
/// changes a password: rewrite the last whitespace-delimited field of that
/// user's row (format: `<user>   <groups...>   <password>`).
fn update_credentials_file(user: &str, pw: &str) {
    let Ok(text) = std::fs::read_to_string(CREDS_FILE) else {
        return;
    };
    let mut out = String::with_capacity(text.len());
    for line in text.lines() {
        let tokens: Vec<&str> = line.split_whitespace().collect();
        if tokens.len() >= 3 && tokens[0] == user {
            let last = tokens[tokens.len() - 1];
            if let Some(pos) = line.rfind(last) {
                out.push_str(&line[..pos]);
                out.push_str(pw);
                out.push('\n');
                continue;
            }
        }
        out.push_str(line);
        out.push('\n');
    }
    let _ = std::fs::write(CREDS_FILE, out);
    let _ = run_ok("chmod", &["600", CREDS_FILE]);
}

fn current_hostname() -> String {
    cmd_stdout("hostname", &["-s"])
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "acreetion-server".into())
}

fn apply_hostname(host: &str) {
    if !run_ok("hostnamectl", &["set-hostname", host]) {
        let _ = std::fs::write("/etc/hostname", format!("{}\n", host));
    }
    // keep the 127.0.1.1 loopback alias in /etc/hosts in sync
    if let Ok(text) = std::fs::read_to_string("/etc/hosts") {
        let mut out = String::new();
        let mut replaced = false;
        for line in text.lines() {
            if line.starts_with("127.0.1.1") {
                out.push_str(&format!("127.0.1.1\t{}.localdomain {}\n", host, host));
                replaced = true;
            } else {
                out.push_str(line);
                out.push('\n');
            }
        }
        if !replaced {
            out.push_str(&format!("127.0.1.1\t{}.localdomain {}\n", host, host));
        }
        let _ = std::fs::write("/etc/hosts", out);
    }
}

fn timezones() -> Vec<String> {
    cmd_stdout("timedatectl", &["list-timezones"])
        .map(|s| s.lines().map(String::from).collect())
        .unwrap_or_default()
}

fn current_timezone() -> String {
    cmd_stdout("timedatectl", &["show", "-p", "Timezone", "--value"])
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "UTC".into())
}

// --- shared header ------------------------------------------------------------

fn header(page: &GtkBox, subtitle: &str) {
    let title = Label::builder()
        .label("Acreetion Experience")
        .css_classes(["title-1"])
        .halign(gtk::Align::Start)
        .build();
    let sub = Label::builder()
        .label(subtitle)
        .css_classes(["dim-label"])
        .halign(gtk::Align::Start)
        .build();
    page.append(&title);
    page.append(&sub);
}

fn page_box() -> GtkBox {
    let page = GtkBox::new(Orientation::Vertical, 12);
    page.set_margin_top(20);
    page.set_margin_bottom(20);
    page.set_margin_start(24);
    page.set_margin_end(24);
    page
}

/// Flexible spacer — pushes the primary action button to the bottom-right of
/// every page so the layout is the same no matter how much content a page
/// has (and the GUI test can hit one known corner).
fn spacer() -> GtkBox {
    let s = GtkBox::new(Orientation::Vertical, 0);
    s.set_vexpand(true);
    s
}

// ==============================================================================
// --install-watch : live installer screen
// ==============================================================================
fn build_installer_watch(app: &Application) {
    let window = ApplicationWindow::builder()
        .application(app)
        .title("Acreetion Experience — Installing AcreetionOS Server")
        .default_width(1100)
        .default_height(700)
        .build();

    let page = page_box();
    header(
        &page,
        "Installing AcreetionOS Server — unattended. The machine reboots by itself when this finishes.",
    );

    let text_view = TextView::builder()
        .editable(false)
        .cursor_visible(false)
        .monospace(true)
        .wrap_mode(gtk::WrapMode::WordChar)
        .build();
    text_view
        .buffer()
        .set_text("Acreetion Experience\n\nWaiting for the installer to start…\n");

    let scroller = ScrolledWindow::builder()
        .hexpand(true)
        .vexpand(true)
        .child(&text_view)
        .build();
    page.append(&scroller);

    // Feed the view: `journalctl -fu acreetionos-server-installer.service` in
    // a reader thread (the service's stdout is the installer log). If the
    // journal can't be read (no systemd-journal?), fall back to tailing
    // /root/calamares.log that the launcher tees.
    let (tx, rx) = mpsc::channel::<String>();
    std::thread::spawn(move || {
        let mut got_lines = 0usize;
        if let Ok(mut child) = Command::new("journalctl")
            .args([
                "-fu",
                INSTALLER_UNIT,
                "--no-hostname",
                "-o",
                "short-iso",
                "-n",
                "200",
            ])
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
        {
            if let Some(out) = child.stdout.take() {
                for line in BufReader::new(out).lines().map_while(Result::ok) {
                    got_lines += 1;
                    if tx.send(format!("{}\n", line)).is_err() {
                        return;
                    }
                }
            }
            let _ = child.kill();
        }
        if got_lines == 0 {
            // file tail fallback
            let mut offset = 0usize;
            loop {
                if let Ok(data) = std::fs::read("/root/calamares.log") {
                    if data.len() > offset {
                        let chunk = String::from_utf8_lossy(&data[offset..]).to_string();
                        offset = data.len();
                        if tx.send(chunk).is_err() {
                            return;
                        }
                    }
                }
                std::thread::sleep(Duration::from_millis(400));
            }
        }
    });

    let buffer = text_view.buffer();
    let adj = scroller.vadjustment();
    gtk::glib::timeout_add_local(Duration::from_millis(120), move || {
        let mut appended = false;
        while let Ok(line) = rx.try_recv() {
            // TextBuffer::insert takes &mut TextIter in gtk4-rs 0.11
            let mut iter = buffer.end_iter();
            buffer.insert(&mut iter, &line);
            appended = true;
        }
        if appended {
            adj.set_value(adj.upper());
        }
        gtk::glib::ControlFlow::Continue
    });

    window.set_child(Some(&page));
    window.present();
}

// ==============================================================================
// --install-watch --tty : text-mode installer screen (the live ISO)
// ==============================================================================
/// The live ISO installer is TTY-only: no X, no window manager, no GUI. This
/// prints the banner and streams the installer journal to the console — the
/// same information the GTK install-watch window shows.
fn run_install_watch_tty() -> ! {
    println!();
    println!("  Acreetion Experience — Installing AcreetionOS Server");
    println!("  unattended auto-install — the machine reboots by itself when this finishes");
    println!();
    println!("  Installer log:");
    println!();

    // Same source as the GTK view: the installer service's journal. `status()`
    // inherits stdout so lines land on the console as they arrive.
    if let Ok(status) = Command::new("journalctl")
        .args([
            "-fu",
            INSTALLER_UNIT,
            "--no-hostname",
            "-o",
            "short-iso",
            "-n",
            "200",
        ])
        .stderr(Stdio::null())
        .status()
    {
        let _ = status;
    }

    // journalctl gone or missing: keep tailing the log the launcher tees.
    let mut offset = 0usize;
    loop {
        if let Ok(data) = std::fs::read("/root/calamares.log") {
            if data.len() > offset {
                use std::io::Write as _;
                let mut out = std::io::stdout().lock();
                let _ = out.write_all(&data[offset..]);
                let _ = out.flush();
                offset = data.len();
            }
        }
        std::thread::sleep(Duration::from_millis(500));
    }
}

// ==============================================================================
// --onboarding : first boot of the installed system
// ==============================================================================
fn build_onboarding(app: &Application) {
    let window = ApplicationWindow::builder()
        .application(app)
        .title("Acreetion Experience — First Boot")
        .default_width(920)
        .default_height(640)
        .build();

    let root = page_box();
    let stack = Stack::new();
    stack.set_vexpand(true);
    stack.set_hexpand(true);
    stack.set_transition_type(gtk::StackTransitionType::SlideLeftRight);
    root.append(&stack);
    window.set_child(Some(&root));

    // ---- page: welcome ----
    {
        let page = page_box();
        header(&page, "First boot setup");
        let body = Label::builder()
            .label(
                "Welcome to AcreetionOS Server!\n\n\
                 This console is running as root with no password yet, so you can get in \
                 before any login screen exists.\n\n\
                 The Acreetion Experience shows you the generated credentials, lets you set \
                 your own passwords, and picks the hostname and timezone. After this, every \
                 boot asks for a normal login.",
            )
            .wrap(true)
            .halign(gtk::Align::Start)
            .build();
        let btn = Button::with_label("Get started");
        btn.set_halign(gtk::Align::End);
        let stack2 = stack.clone();
        btn.connect_clicked(move |_| {
            stack2.set_visible_child_name("creds");
        });
        page.append(&body);
        page.append(&spacer());
        page.append(&btn);
        stack.add_named(&page, Some("welcome"));
    }

    // ---- page: generated credentials ----
    {
        let page = page_box();
        header(&page, "Generated credentials");
        let text = std::fs::read_to_string(CREDS_FILE).unwrap_or_else(|_| {
            "No /root/.credentials.txt found — no generated credentials to show.".into()
        });
        let view = TextView::builder()
            .editable(false)
            .cursor_visible(false)
            .monospace(true)
            .build();
        view.buffer().set_text(&text);
        let scroller = ScrolledWindow::builder().vexpand(true).child(&view).build();
        let btn = Button::with_label("Set your passwords");
        btn.set_halign(gtk::Align::End);
        let stack2 = stack.clone();
        btn.connect_clicked(move |_| {
            stack2.set_visible_child_name("passwords");
        });
        page.append(&scroller);
        page.append(&btn);
        stack.add_named(&page, Some("creds"));
    }

    // ---- page: passwords ----
    let account_entries: Rc<Vec<(String, Entry)>> = {
        let page = page_box();
        header(&page, "Passwords — leave a field blank to keep the generated one");
        let grid = Grid::new();
        grid.set_row_spacing(10);
        grid.set_column_spacing(14);
        grid.set_vexpand(true);
        grid.set_valign(gtk::Align::Start);
        let mut entries = Vec::new();
        for (row, user) in ACCOUNTS.iter().enumerate() {
            let label = Label::new(Some(user));
            label.set_halign(gtk::Align::End);
            let entry = Entry::builder()
                .hexpand(true)
                .visibility(false)
                .placeholder_text("new password (no spaces)")
                .build();
            grid.attach(&label, 0, row as i32, 1, 1);
            grid.attach(&entry, 1, row as i32, 1, 1);
            entries.push((user.to_string(), entry));
        }
        entries.shrink_to_fit();
        let entries = Rc::new(entries);

        let status = Label::builder().halign(gtk::Align::Start).build();
        let btn_row = GtkBox::new(Orientation::Horizontal, 8);
        let keep = Button::with_label("Keep generated passwords");
        let save = Button::with_label("Save passwords and continue");
        btn_row.set_halign(gtk::Align::End);
        btn_row.append(&keep);
        btn_row.append(&save);

        {
            let stack2 = stack.clone();
            keep.connect_clicked(move |_| {
                stack2.set_visible_child_name("hostname");
            });
        }
        {
            let stack2 = stack.clone();
            let entries2 = entries.clone();
            let status2 = status.clone();
            save.connect_clicked(move |_| {
                let mut changed = 0u32;
                let mut failed: Vec<String> = Vec::new();
                for (user, entry) in entries2.iter() {
                    let pw = entry.text().to_string();
                    if pw.is_empty() {
                        continue;
                    }
                    if pw.chars().any(|c| c.is_whitespace()) {
                        failed.push(format!("{}: whitespace not allowed", user));
                        continue;
                    }
                    if set_password(user, &pw) {
                        update_credentials_file(user, &pw);
                        entry.set_text("");
                        changed += 1;
                    } else {
                        failed.push(format!("{}: chpasswd failed", user));
                    }
                }
                if failed.is_empty() {
                    status2.set_text(&format!("{} password(s) updated.", changed));
                    stack2.set_visible_child_name("hostname");
                } else {
                    status2.set_text(&failed.join(" · "));
                }
            });
        }

        page.append(&grid);
        page.append(&status);
        page.append(&btn_row);
        stack.add_named(&page, Some("passwords"));
        entries
    };
    let _ = &account_entries;

    // ---- page: hostname ----
    let host_entry = Entry::builder()
        .hexpand(true)
        .text(current_hostname())
        .placeholder_text("hostname (no spaces)")
        .build();
    {
        let page = page_box();
        header(&page, "Hostname");
        let status = Label::builder().halign(gtk::Align::Start).build();
        let btn = Button::with_label("Next");
        btn.set_halign(gtk::Align::End);
        {
            let stack2 = stack.clone();
            let host2 = host_entry.clone();
            let status2 = status.clone();
            btn.connect_clicked(move |_| {
                let host = host2.text().trim().to_string();
                if host.is_empty() || host.chars().any(|c| c.is_whitespace()) {
                    status2.set_text("Hostname must be non-empty and without spaces.");
                    return;
                }
                apply_hostname(&host);
                stack2.set_visible_child_name("timezone");
            });
        }
        page.append(&host_entry);
        page.append(&spacer());
        page.append(&status);
        page.append(&btn);
        stack.add_named(&page, Some("hostname"));
    }

    // ---- page: timezone ----
    let tz_list = Rc::new(timezones());
    let tz_entry = Entry::builder()
        .hexpand(true)
        .text(current_timezone())
        .placeholder_text("timezone (e.g. UTC, America/Chicago)")
        .build();
    {
        let page = page_box();
        header(&page, "Timezone");
        let status = Label::builder().halign(gtk::Align::Start).build();
        let btn = Button::with_label("Next");
        btn.set_halign(gtk::Align::End);
        {
            let stack2 = stack.clone();
            let entry2 = tz_entry.clone();
            let tz_list2 = tz_list.clone();
            let status2 = status.clone();
            btn.connect_clicked(move |_| {
                let tz = entry2.text().trim().to_string();
                if tz.is_empty() || !tz_list2.iter().any(|z| z == &tz) {
                    status2.set_text("Not a known timezone — pick one from the list (try UTC).");
                    return;
                }
                if !run_ok("timedatectl", &["set-timezone", &tz]) {
                    status2.set_text("timedatectl set-timezone failed.");
                    return;
                }
                stack2.set_visible_child_name("gui");
            });
        }
        page.append(&tz_entry);
        page.append(&spacer());
        page.append(&status);
        page.append(&btn);
        stack.add_named(&page, Some("timezone"));
    }

    // ---- page: keep GUI / strip to TTY ----
    let strip_choice = Rc::new(Cell::new(false));
    {
        let page = page_box();
        header(&page, "Desktop or TTY-only?");
        let keep = CheckButton::with_label("Keep the Cinnamon desktop (GUI + server tools)");
        let strip = CheckButton::with_label("Strip to TTY-only (removes the desktop, frees ~500MB)");
        strip.set_group(Some(&keep));
        keep.set_active(true);
        let note = Label::builder()
            .label("You can change your mind later: sudo acreetionos-strip-gui / sudo acreetionos-install-gui")
            .wrap(true)
            .halign(gtk::Align::Start)
            .css_classes(["dim-label"])
            .build();
        let btn = Button::with_label("Next");
        btn.set_halign(gtk::Align::End);
        {
            let stack2 = stack.clone();
            let strip2 = strip.clone();
            let choice2 = strip_choice.clone();
            btn.connect_clicked(move |_| {
                choice2.set(strip2.is_active());
                stack2.set_visible_child_name("finish");
            });
        }
        page.append(&keep);
        page.append(&strip);
        page.append(&note);
        page.append(&spacer());
        page.append(&btn);
        stack.add_named(&page, Some("gui"));
    }

    // ---- page: finish ----
    {
        let page = page_box();
        header(&page, "Setup complete");
        let body = Label::builder()
            .label(
                "AcreetionOS Server is ready.\n\n\
                 Log in as admin (or root) with the password you just set. Credentials are \
                 also saved in /root/.credentials.txt.\n\n\
                 This setup won't run again.",
            )
            .wrap(true)
            .halign(gtk::Align::Start)
            .build();
        let btn = Button::with_label("Finish");
        btn.set_halign(gtk::Align::End);
        {
            let app2 = app.clone();
            let choice2 = strip_choice.clone();
            btn.connect_clicked(move |_| {
                // Once-only marker — the service checks it and disables itself.
                let _ = std::fs::write(MARKER, format!("{}\n", current_timezone_or_date()));
                let _ = run_ok("systemctl", &["disable", "acreetionos-firstboot.service"]);
                if choice2.get() {
                    // Ask/take the GUI down. Blocks the UI until it's done; it
                    // ends with a reboot.
                    let _ = Command::new("/usr/local/bin/acreetionos-strip-gui")
                        .arg("gui")
                        .status();
                }
                app2.quit();
            });
        }
        page.append(&body);
        page.append(&spacer());
        page.append(&btn);
        stack.add_named(&page, Some("finish"));
    }

    stack.set_visible_child_name("welcome");
    window.present();
}

fn current_timezone_or_date() -> String {
    cmd_stdout("date", &["-u", "+%Y-%m-%dT%H:%M:%SZ"]).unwrap_or_else(|| "done".into())
}

// ==============================================================================

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let install_watch = args.iter().any(|a| a == "--install-watch");
    let force_tty = args.iter().any(|a| a == "--tty");
    // The live installer runs on a plain console (no DISPLAY) -> text mode.
    // --tty forces it (the test suite uses that inside X).
    let no_display = std::env::var_os("DISPLAY").is_none()
        && std::env::var_os("WAYLAND_DISPLAY").is_none();
    if install_watch && (force_tty || no_display) {
        run_install_watch_tty();
    }

    let app = Application::builder().application_id(APP_ID).build();
    app.connect_activate(move |app| {
        if install_watch {
            build_installer_watch(app);
        } else {
            build_onboarding(app);
        }
    });
    // Don't hand our own flags to GApplication — its option parser rejects
    // unknown arguments with "Unknown option --onboarding". We've already
    // read the mode above, so run with just argv[0].
    let prog = args.first().cloned().unwrap_or_default();
    app.run_with_args(&[prog.as_str()]);
}
