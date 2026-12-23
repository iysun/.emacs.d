//! iys-hover-ui: lightweight hover and lspmux completion overlay helper.
//!
//! One process owns up to two hidden-until-needed windows (hover card and
//! completion list). Emacs talks to it over newline-delimited JSON on
//! stdin/stdout. Rendering is pure software: winit window + softbuffer
//! backbuffer + tiny-skia shapes + fontdue glyphs.

use std::io::{self, BufRead, Write};
use std::num::NonZeroU32;
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use tiny_skia::{Color, FillRule, Paint, Path, PathBuilder, Pixmap, Stroke, Transform};
use winit::application::ApplicationHandler;
use winit::dpi::{LogicalSize, PhysicalPosition, PhysicalSize};
use winit::event::{ElementState, MouseButton, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop};
use winit::keyboard::{Key, ModifiersState, NamedKey};
use winit::window::{Window, WindowId};
#[cfg(not(windows))]
use winit::window::WindowLevel;

#[cfg(windows)]
mod native_window {
    use std::collections::HashMap;
    use std::ffi::c_void;
    use std::sync::{Mutex, OnceLock};

    type Hwnd = *mut c_void;

    #[link(name = "user32")]
    extern "system" {
        fn GetWindowLongPtrW(hwnd: Hwnd, index: i32) -> isize;
        fn SetWindowLongPtrW(hwnd: Hwnd, index: i32, value: isize) -> isize;
        fn SetWindowPos(
            hwnd: Hwnd,
            after: Hwnd,
            x: i32,
            y: i32,
            cx: i32,
            cy: i32,
            flags: u32,
        ) -> i32;
        fn GetSystemMetrics(index: i32) -> i32;
        fn CallWindowProcW(prev: isize, hwnd: Hwnd, msg: u32, wparam: usize, lparam: isize) -> isize;
        fn DefWindowProcW(hwnd: Hwnd, msg: u32, wparam: usize, lparam: isize) -> isize;
    }

    const GWL_EXSTYLE: i32 = -20;
    const WS_EX_NOACTIVATE: isize = 0x0800_0000;
    const GWLP_HWNDPARENT: i32 = -8;
    const GWLP_WNDPROC: i32 = -4;
    const WM_MOUSEACTIVATE: u32 = 0x0021;
    const MA_NOACTIVATE: isize = 3;
    const HWND_TOP: Hwnd = std::ptr::null_mut();
    const SWP_NOACTIVATE: u32 = 0x0010;
    const SWP_SHOWWINDOW: u32 = 0x0040;
    const SWP_NOSIZE: u32 = 0x0001;

    static ORIGINAL_PROCS: OnceLock<Mutex<HashMap<isize, isize>>> = OnceLock::new();

    unsafe extern "system" fn no_activate_wndproc(
        hwnd: Hwnd,
        msg: u32,
        wparam: usize,
        lparam: isize,
    ) -> isize {
        if msg == WM_MOUSEACTIVATE {
            return MA_NOACTIVATE;
        }
        let table = ORIGINAL_PROCS.get_or_init(|| Mutex::new(HashMap::new()));
        let prev = table
            .lock()
            .ok()
            .and_then(|map| map.get(&(hwnd as isize)).copied());
        if let Some(prev) = prev {
            CallWindowProcW(prev, hwnd, msg, wparam, lparam)
        } else {
            DefWindowProcW(hwnd, msg, wparam, lparam)
        }
    }

    // winit resets the window style/proc on some events; hook every redraw.
    pub fn hook_wndproc(hwnd: isize) {
        let h = hwnd as Hwnd;
        unsafe {
            let current = GetWindowLongPtrW(h, GWLP_WNDPROC);
            if current == no_activate_wndproc as *const () as usize as isize {
                return;
            }
            let table = ORIGINAL_PROCS.get_or_init(|| Mutex::new(HashMap::new()));
            let mut map = match table.lock() {
                Ok(map) => map,
                Err(_) => return,
            };
            let prev = SetWindowLongPtrW(h, GWLP_WNDPROC, no_activate_wndproc as *const () as usize as isize);
            if prev != 0 {
                map.insert(hwnd, prev);
            }
        }
    }

    pub fn no_activate(hwnd: isize) {
        let h = hwnd as Hwnd;
        unsafe {
            let style = GetWindowLongPtrW(h, GWL_EXSTYLE);
            if style & WS_EX_NOACTIVATE == 0 {
                SetWindowLongPtrW(h, GWL_EXSTYLE, style | WS_EX_NOACTIVATE);
            }
        }
    }

    pub fn screen_size() -> (i32, i32) {
        unsafe { (GetSystemMetrics(0), GetSystemMetrics(1)) }
    }
    pub fn set_owner(hwnd: isize, parent: isize) {
        unsafe {
            SetWindowLongPtrW(hwnd as Hwnd, GWLP_HWNDPARENT, parent);
        }
    }

    pub fn show(hwnd: isize, x: i32, y: i32, width: i32, height: i32) {
        no_activate(hwnd);
        unsafe {
            SetWindowPos(
                hwnd as Hwnd,
                HWND_TOP,
                x,
                y,
                width,
                height,
                SWP_NOACTIVATE | SWP_SHOWWINDOW,
            );
        }
    }

    // Keep the window mapped and move it off-screen: hiding it with ShowWindow
    // stops winit's event loop from waking up for later show commands.
    pub fn hide(hwnd: isize) {
        unsafe {
            SetWindowPos(
                hwnd as Hwnd,
                HWND_TOP,
                -32000,
                -32000,
                0,
                0,
                SWP_NOACTIVATE | SWP_NOSIZE,
            );
        }
    }
}

#[cfg(windows)]
fn window_hwnd(window: &Window) -> Option<isize> {
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    match window.window_handle().ok()?.as_raw() {
        RawWindowHandle::Win32(win) => Some(win.hwnd.get() as isize),
        _ => None,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PanelKind {
    Hover,
    Completions,
}

#[derive(Clone, Copy, Debug)]
struct Rgb(u8, u8, u8);

impl Rgb {
    fn mix(self, other: Rgb, t: f32) -> Rgb {
        let t = t.clamp(0.0, 1.0);
        let blend = |a: u8, b: u8| -> u8 {
            ((a as f32) * (1.0 - t) + (b as f32) * t).round() as u8
        };
        Rgb(
            blend(self.0, other.0),
            blend(self.1, other.1),
            blend(self.2, other.2),
        )
    }

    fn color(self) -> Color {
        Color::from_rgba8(self.0, self.1, self.2, 255)
    }
}

#[derive(Clone, Copy, Debug)]
struct Palette {
    bg: Rgb,
    fg: Rgb,
    accent: Rgb,
    border: Rgb,
    muted: Rgb,
    selected_bg: Rgb,
    selected_fg: Rgb,
    ok: Rgb,
    error: Rgb,
}

impl Default for Palette {
    fn default() -> Self {
        Self {
            bg: Rgb(0x2b, 0x29, 0x2f),
            fg: Rgb(0xe6, 0xe0, 0xe9),
            accent: Rgb(0xd0, 0xbc, 0xff),
            border: Rgb(0x49, 0x45, 0x4e),
            muted: Rgb(0x94, 0x8f, 0x99),
            selected_bg: Rgb(0x4f, 0x37, 0x8b),
            selected_fg: Rgb(0xe6, 0xe0, 0xe9),
            ok: Rgb(0x7f, 0xff, 0x9a),
            error: Rgb(0xff, 0x72, 0x8f),
        }
    }
}

#[derive(Clone, Debug)]
struct CompletionItem {
    label: String,
    note: String,
    deprecated: bool,
}

#[derive(Clone, Debug)]
enum PanelBody {
    Hover(String),
    Completions {
        prefix: String,
        items: Vec<CompletionItem>,
        start: usize,
        selected: i64,
    },
}

#[derive(Clone, Debug)]
struct PanelConfig {
    anchor_x: f32,
    anchor_y: f32,
    width: f32,
    height: f32,
    font_size: f32,
    font_family: String,
    palette: Palette,
    body: PanelBody,
    parent_hwnd: Option<isize>,
}

#[derive(Clone, Copy, Debug, Default)]
struct HitRect {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
}

impl HitRect {
    fn contains(self, x: f32, y: f32) -> bool {
        x >= self.x && x < self.x + self.w && y >= self.y && y < self.y + self.h
    }
}

#[derive(Clone, Debug, Default)]
struct HitAreas {
    copy: Option<HitRect>,
    close: Option<HitRect>,
    rows: Vec<(HitRect, usize)>,
}

struct Panel {
    window: Option<Arc<Window>>,
    visible: bool,
    cfg: Option<PanelConfig>,
    copied_until: Option<Instant>,
    hit: HitAreas,
}

impl Panel {
    fn new() -> Self {
        Self {
            window: None,
            visible: false,
            cfg: None,
            copied_until: None,
            hit: HitAreas::default(),
        }
    }
}

struct LoadedFont {
    font: fontdue::Font,
}

struct Fonts {
    fonts: Vec<LoadedFont>,
}

fn read_face_source(source: &fontdb::Source) -> Option<Vec<u8>> {
    match source {
        fontdb::Source::File(path) => std::fs::read(path).ok(),
        fontdb::Source::SharedFile(path, _) => std::fs::read(path).ok(),
        fontdb::Source::Binary(data) => {
            let bytes: &[u8] = data.as_ref().as_ref();
            Some(bytes.to_vec())
        }
    }
}

impl Fonts {
    fn load(requested: &str) -> Self {
        let mut db = fontdb::Database::new();
        db.load_system_fonts();
        let wanted = [
            requested,
            "FiraCode Nerd Font",
            "Fira Code Nerd Font",
            "Cascadia Mono",
            "Consolas",
            "DejaVu Sans Mono",
            "Liberation Mono",
            "Noto Sans Mono",
            "Noto Sans CJK SC",
            "Noto Sans SC",
            "Source Han Sans SC",
            "Microsoft YaHei UI",
            "Microsoft YaHei",
            "WenQuanYi Micro Hei",
            "DejaVu Sans",
            "Arial Unicode MS",
        ];
        let mut seen = std::collections::HashSet::new();
        let mut fonts = Vec::new();
        for want in wanted {
            if want.is_empty() {
                continue;
            }
            let key = want.to_ascii_lowercase();
            if !seen.insert(key) {
                continue;
            }
            let found = db.faces().find(|face| {
                face.families
                    .iter()
                    .any(|(family, _)| family.eq_ignore_ascii_case(want))
            });
            let Some(face) = found else { continue };
            let Some(bytes) = read_face_source(&face.source) else {
                continue;
            };
            let settings = fontdue::FontSettings {
                collection_index: face.index,
                ..Default::default()
            };
            if let Ok(font) = fontdue::Font::from_bytes(bytes, settings) {
                fonts.push(LoadedFont { font });
            }
        }
        if fonts.is_empty() {
            for face in db.faces().take(4) {
                let Some(bytes) = read_face_source(&face.source) else {
                    continue;
                };
                let settings = fontdue::FontSettings {
                    collection_index: face.index,
                    ..Default::default()
                };
                if let Ok(font) = fontdue::Font::from_bytes(bytes, settings) {
                    fonts.push(LoadedFont { font });
                }
            }
        }
        Self { fonts }
    }

    fn font_for(&self, ch: char) -> Option<&fontdue::Font> {
        self.fonts
            .iter()
            .find(|f| f.font.has_glyph(ch))
            .or_else(|| self.fonts.first())
            .map(|f| &f.font)
    }

    fn advance(&self, ch: char, px: f32) -> f32 {
        let Some(font) = self.font_for(ch) else {
            return px * 0.55;
        };
        let adv = font.metrics(ch, px).advance_width;
        if ch == '\t' {
            adv.max(px * 0.3) * 4.0
        } else if adv > 0.0 {
            adv
        } else {
            px * 0.4
        }
    }

    fn width(&self, text: &str, px: f32) -> f32 {
        text.chars().map(|ch| self.advance(ch, px)).sum()
    }

    fn ascent(&self, px: f32) -> f32 {
        self.fonts
            .first()
            .and_then(|f| f.font.horizontal_line_metrics(px).map(|m| m.ascent))
            .unwrap_or(px * 0.8)
    }
}

fn parse_hex(s: &str) -> Option<Rgb> {
    let s = s.trim().trim_start_matches('#');
    if s.len() < 6 {
        return None;
    }
    Some(Rgb(
        u8::from_str_radix(&s[0..2], 16).ok()?,
        u8::from_str_radix(&s[2..4], 16).ok()?,
        u8::from_str_radix(&s[4..6], 16).ok()?,
    ))
}

fn parse_palette(value: Option<&Value>) -> Palette {
    let default = Palette::default();
    let pick = |key: &str, fallback: Rgb| -> Rgb {
        value
            .and_then(|v| v.get(key))
            .and_then(Value::as_str)
            .and_then(parse_hex)
            .unwrap_or(fallback)
    };
    Palette {
        bg: pick("bg", default.bg),
        fg: pick("fg", default.fg),
        accent: pick("accent", default.accent),
        border: pick("border", default.border),
        muted: pick("muted", default.muted),
        selected_bg: pick("selected_bg", default.selected_bg),
        selected_fg: pick("selected_fg", default.selected_fg),
        ok: pick("ok", default.ok),
        error: pick("error", default.error),
    }
}

fn num(value: &Value, key: &str) -> Option<f32> {
    value
        .get(key)
        .and_then(Value::as_f64)
        .map(|v| v as f32)
        .filter(|v| v.is_finite())
}

fn parse_parent_hwnd(value: &Value) -> Option<isize> {
    let raw = value
        .get("parent_hwnd")
        .or_else(|| value.get("parent_id"))?;
    let n = if let Some(n) = raw.as_i64() {
        n
    } else if let Some(n) = raw.as_u64() {
        i64::try_from(n).ok()?
    } else {
        raw.as_str()?.trim().parse::<i64>().ok()?
    };
    if n > 0 && n <= isize::MAX as i64 {
        Some(n as isize)
    } else {
        None
    }
}

fn parse_hover(value: &Value) -> Option<PanelConfig> {
    let text = value.get("text").and_then(Value::as_str)?.to_string();
    let font_size = num(value, "font_size").filter(|v| *v > 0.0).unwrap_or(14.0);
    let width = num(value, "width").filter(|v| *v > 0.0).unwrap_or(640.0);
    let height = num(value, "height").filter(|v| *v > 0.0).unwrap_or(220.0);
    Some(PanelConfig {
        anchor_x: num(value, "x").unwrap_or(0.0),
        anchor_y: num(value, "y").unwrap_or(0.0),
        width,
        height,
        font_size,
        font_family: value
            .get("font_family")
            .and_then(Value::as_str)
            .unwrap_or("FiraCode Nerd Font")
            .to_string(),
        palette: parse_palette(value.get("palette")),
        parent_hwnd: parse_parent_hwnd(value),
        body: PanelBody::Hover(text),
    })
}

fn parse_completions(value: &Value) -> Option<PanelConfig> {
    let items: Vec<CompletionItem> = value
        .get("items")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .map(|it| CompletionItem {
                    label: it
                        .get("label")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    note: it
                        .get("note")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_string(),
                    deprecated: it
                        .get("deprecated")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                })
                .collect()
        })
        .unwrap_or_default();
    if items.is_empty() {
        return None;
    }
    let font_size = num(value, "font_size").filter(|v| *v > 0.0).unwrap_or(14.0);
    let width = num(value, "width").filter(|v| *v > 0.0).unwrap_or(560.0);
    let height = num(value, "height")
        .filter(|v| *v > 0.0)
        .unwrap_or(2.0 * 6.0 + font_size * 1.65 * items.len() as f32);
    Some(PanelConfig {
        anchor_x: num(value, "x").unwrap_or(0.0),
        anchor_y: num(value, "y").unwrap_or(0.0),
        width,
        height,
        font_size,
        font_family: value
            .get("font_family")
            .and_then(Value::as_str)
            .unwrap_or("FiraCode Nerd Font")
            .to_string(),
        palette: parse_palette(value.get("palette")),
        parent_hwnd: parse_parent_hwnd(value),
        body: PanelBody::Completions {
            prefix: value
                .get("prefix")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            items,
            start: value
                .get("start")
                .and_then(Value::as_u64)
                .unwrap_or(0) as usize,
            selected: value.get("selected").and_then(Value::as_i64).unwrap_or(-1),
        },
    })
}

enum UserCmd {
    Json(Value),
    Quit,
}

fn parse_line(line: &str) -> Option<UserCmd> {
    let value: Value = serde_json::from_str(line).ok()?;
    match value.get("cmd").and_then(Value::as_str)? {
        "quit" => Some(UserCmd::Quit),
        _ => Some(UserCmd::Json(value)),
    }
}

struct App {
    hover: Panel,
    completions: Panel,
    fonts: Option<Arc<Fonts>>,
    font_family: Option<String>,
    cursor: (f64, f64),
    modifiers: ModifiersState,
}

impl App {
    fn new() -> Self {
        Self {
            hover: Panel::new(),
            completions: Panel::new(),
            fonts: None,
            font_family: None,
            cursor: (0.0, 0.0),
            modifiers: ModifiersState::empty(),
        }
    }

    fn panel_mut(&mut self, kind: PanelKind) -> &mut Panel {
        match kind {
            PanelKind::Hover => &mut self.hover,
            PanelKind::Completions => &mut self.completions,
        }
    }

    fn ensure_fonts(&mut self, family: &str) {
        if self.font_family.as_deref() == Some(family) && self.fonts.is_some() {
            return;
        }
        self.fonts = Some(Arc::new(Fonts::load(family)));
        self.font_family = Some(family.to_string());
    }

    fn show_panel(&mut self, event_loop: &ActiveEventLoop, kind: PanelKind, cfg: PanelConfig) {
        self.ensure_fonts(&cfg.font_family);
        let panel = self.panel_mut(kind);
        panel.cfg = Some(cfg);
        panel.copied_until = None;
        panel.visible = true;
        let window = if let Some(win) = panel.window.clone() {
            win
        } else {
            let Some(cfg) = panel.cfg.as_ref() else {
                return;
            };
            let attrs = {
                let attrs = Window::default_attributes()
                    .with_title(match kind {
                        PanelKind::Hover => "iys-hover-ui",
                        PanelKind::Completions => "iys-hover-ui-completions",
                    })
                    .with_inner_size(LogicalSize::new(cfg.width as f64, cfg.height as f64))
                    .with_decorations(false)
                    .with_resizable(false)
                    .with_visible(false)
                    .with_active(false);
                #[cfg(not(windows))]
                let attrs = attrs.with_window_level(WindowLevel::AlwaysOnTop);
                #[cfg(windows)]
                {
                    use winit::platform::windows::WindowAttributesExtWindows;
                    attrs.with_skip_taskbar(true)
                }
                #[cfg(not(windows))]
                attrs
            };
            match event_loop.create_window(attrs) {
                Ok(win) => {
                    let win = Arc::new(win);
                    panel.window = Some(win.clone());
                    win
                }
                Err(err) => {
                    eprintln!("iys-hover-ui: create window failed: {err}");
                    panel.visible = false;
                    return;
                }
            }
        };
        #[cfg(windows)]
        if let (Some(parent), Some(hwnd)) = (
            panel.cfg.as_ref().and_then(|c| c.parent_hwnd),
            window_hwnd(&window),
        ) {
            native_window::set_owner(hwnd, parent);
        }
        #[cfg(windows)]
        if let Some(hwnd) = window_hwnd(&window) {
            native_window::hook_wndproc(hwnd);
        }
        position_and_show(panel, &window, kind);
        window.request_redraw();
    }

    fn panel_mut_ref(&mut self, kind: PanelKind) -> &mut Panel {
        self.panel_mut(kind)
    }

    fn hide_panel(&mut self, kind: PanelKind) {
        let panel = self.panel_mut(kind);
        if let Some(window) = panel.window.clone() {
            hide_window(&window);
        }
        panel.visible = false;
        panel.copied_until = None;
        panel.hit = HitAreas::default();
    }
}

fn position_and_show(panel: &mut Panel, window: &Arc<Window>, kind: PanelKind) {
    let Some(cfg) = panel.cfg.as_ref() else {
        return;
    };
    let scale = window.scale_factor() as f32;
    let phys_w = (cfg.width * scale).round().max(120.0) as i32;
    let phys_h = (cfg.height * scale).round().max(40.0) as i32;
    let font_px = cfg.font_size * scale;
    let (offset_x, offset_y) = match kind {
        PanelKind::Hover => (18.0 * scale, 24.0 * scale),
        PanelKind::Completions => (2.0 * scale, font_px * 1.45 + 4.0 * scale),
    };
    #[cfg(windows)]
    let (screen_x, screen_y, screen_w, screen_h) = {
        let (w, h) = native_window::screen_size();
        (0.0_f32, 0.0_f32, w as f32, h as f32)
    };
    #[cfg(not(windows))]
    let (screen_x, screen_y, screen_w, screen_h) = window
        .current_monitor()
        .map(|m| {
            let pos = m.position();
            let size = m.size();
            (
                pos.x as f32,
                pos.y as f32,
                size.width as f32,
                size.height as f32,
            )
        })
        .unwrap_or((0.0, 0.0, 1920.0, 1080.0));
    let margin = 12.0 * scale;
    let w = phys_w as f32;
    let h = phys_h as f32;
    let mut left = cfg.anchor_x + offset_x;
    if left + w > screen_x + screen_w - margin {
        left = screen_x + screen_w - w - margin;
    }
    left = left.max(screen_x + margin);
    let mut top = cfg.anchor_y + offset_y;
    if top + h > screen_y + screen_h - margin {
        top = cfg.anchor_y - h - 8.0 * scale;
    }
    let max_top = (screen_y + screen_h - h - margin).max(screen_y + margin);
    top = top.max(screen_y + margin).min(max_top);
    #[cfg(windows)]
    {
        if let Some(hwnd) = window_hwnd(window) {
            native_window::show(hwnd, left.round() as i32, top.round() as i32, phys_w, phys_h);
        } else {
            let _ = window.request_inner_size(PhysicalSize::new(phys_w as u32, phys_h as u32));
            window.set_outer_position(PhysicalPosition::new(left.round() as i32, top.round() as i32));
            window.set_visible(true);
        }
    }
    #[cfg(not(windows))]
    {
        let _ = window.request_inner_size(PhysicalSize::new(phys_w as u32, phys_h as u32));
        window.set_outer_position(PhysicalPosition::new(
            left.round() as i32,
            top.round() as i32,
        ));
        window.set_visible(true);
    }
    panel.visible = true;
}

fn hide_window(window: &Arc<Window>) {
    #[cfg(windows)]
    {
        if let Some(hwnd) = window_hwnd(window) {
            native_window::hide(hwnd);
            return;
        }
    }
    #[cfg(not(windows))]
    {
        window.set_visible(false);
    }
    #[cfg(windows)]
    window.set_visible(false);
}

fn rounded_rect_path(x: f32, y: f32, w: f32, h: f32, radius: f32) -> Option<Path> {
    if w <= 0.0 || h <= 0.0 {
        return None;
    }
    let r = radius.min(w / 2.0).min(h / 2.0).max(0.0);
    let mut pb = PathBuilder::new();
    pb.move_to(x + r, y);
    pb.line_to(x + w - r, y);
    pb.quad_to(x + w, y, x + w, y + r);
    pb.line_to(x + w, y + h - r);
    pb.quad_to(x + w, y + h, x + w - r, y + h);
    pb.line_to(x + r, y + h);
    pb.quad_to(x, y + h, x, y + h - r);
    pb.line_to(x, y + r);
    pb.quad_to(x, y, x + r, y);
    pb.close();
    pb.finish()
}

fn fill_round_rect(pixmap: &mut Pixmap, x: f32, y: f32, w: f32, h: f32, radius: f32, color: Rgb) {
    let Some(path) = rounded_rect_path(x, y, w, h, radius) else {
        return;
    };
    let mut paint = Paint::default();
    paint.set_color(color.color());
    pixmap.fill_path(
        &path,
        &paint,
        FillRule::Winding,
        Transform::identity(),
        None,
    );
}

fn stroke_round_rect(
    pixmap: &mut Pixmap,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    radius: f32,
    color: Rgb,
    width: f32,
) {
    let Some(path) = rounded_rect_path(x, y, w, h, radius) else {
        return;
    };
    let mut paint = Paint::default();
    paint.set_color(color.color());
    let stroke = Stroke {
        width: width.max(1.0),
        ..Default::default()
    };
    pixmap.stroke_path(&path, &paint, &stroke, Transform::identity(), None);
}

fn blend_pixel(
    pixmap: &mut Pixmap,
    x: i32,
    y: i32,
    color: Rgb,
    coverage: u8,
    clip_bottom: i32,
) {
    if coverage == 0 || clip_bottom <= 0 {
        return;
    }
    let pw = pixmap.width() as i32;
    let ph = pixmap.height() as i32;
    if x < 0 || x >= pw || y < 0 || y >= ph || y >= clip_bottom {
        return;
    }
    let idx = ((y * pw + x) * 4) as usize;
    let a = coverage as u32;
    let inv = 255 - a;
    let sr = (color.0 as u32 * a + 127) / 255;
    let sg = (color.1 as u32 * a + 127) / 255;
    let sb = (color.2 as u32 * a + 127) / 255;
    let data = pixmap.data_mut();
    let dr = data[idx] as u32;
    let dg = data[idx + 1] as u32;
    let db = data[idx + 2] as u32;
    data[idx] = (sr + (dr * inv + 127) / 255).min(255) as u8;
    data[idx + 1] = (sg + (dg * inv + 127) / 255).min(255) as u8;
    data[idx + 2] = (sb + (db * inv + 127) / 255).min(255) as u8;
    data[idx + 3] = 255;
}

fn draw_glyph(
    pixmap: &mut Pixmap,
    fonts: &Fonts,
    ch: char,
    pen_x: f32,
    baseline: f32,
    px: f32,
    color: Rgb,
    clip_bottom: i32,
) {
    let Some(font) = fonts.font_for(ch) else {
        return;
    };
    let (metrics, bitmap) = font.rasterize(ch, px);
    if metrics.width == 0 || metrics.height == 0 {
        return;
    }
    let gx = pen_x.round() as i32 + metrics.xmin;
    let gy = baseline.round() as i32 - (metrics.ymin + metrics.height as i32);
    for row in 0..metrics.height {
        for col in 0..metrics.width {
            let cov = bitmap[row * metrics.width + col];
            if cov > 0 {
                blend_pixel(
                    pixmap,
                    gx + col as i32,
                    gy + row as i32,
                    color,
                    cov,
                    clip_bottom,
                );
            }
        }
    }
}

fn draw_text(
    pixmap: &mut Pixmap,
    fonts: &Fonts,
    text: &str,
    x: f32,
    baseline: f32,
    px: f32,
    color: Rgb,
    clip_bottom: i32,
) -> f32 {
    let mut pen = x;
    for ch in text.chars() {
        let adv = fonts.advance(ch, px);
        if ch != ' ' && ch != '\t' {
            draw_glyph(pixmap, fonts, ch, pen, baseline, px, color, clip_bottom);
        }
        pen += adv;
    }
    pen
}

fn truncate_to_width(fonts: &Fonts, text: &str, px: f32, max_width: f32) -> String {
    if fonts.width(text, px) <= max_width {
        return text.to_string();
    }
    let ellipsis = "…";
    let ew = fonts.width(ellipsis, px);
    let mut out = String::new();
    let mut used = 0.0;
    for ch in text.chars() {
        let adv = fonts.advance(ch, px);
        if used + adv + ew > max_width {
            break;
        }
        out.push(ch);
        used += adv;
    }
    out.push_str(ellipsis);
    out
}

fn wrap_text(fonts: &Fonts, text: &str, px: f32, max_width: f32) -> Vec<String> {
    let space_w = fonts.advance(' ', px);
    let mut lines = Vec::new();
    for raw in text.split('\n') {
        if raw.trim().is_empty() {
            lines.push(String::new());
            continue;
        }
        let mut current = String::new();
        let mut current_w = 0.0f32;
        for word in raw.split_whitespace() {
            let word_w = fonts.width(word, px);
            if word_w > max_width {
                if !current.is_empty() {
                    lines.push(current);
                }
                let mut chunk = String::new();
                let mut chunk_w = 0.0f32;
                for ch in word.chars() {
                    let adv = fonts.advance(ch, px);
                    if !chunk.is_empty() && chunk_w + adv > max_width {
                        lines.push(chunk);
                        chunk = String::new();
                        chunk_w = 0.0;
                    }
                    chunk.push(ch);
                    chunk_w += adv;
                }
                current = chunk;
                current_w = chunk_w;
                continue;
            }
            if current.is_empty() {
                current.push_str(word);
                current_w = word_w;
            } else if current_w + space_w + word_w <= max_width {
                current.push(' ');
                current.push_str(word);
                current_w += space_w + word_w;
            } else {
                lines.push(current);
                current = word.to_string();
                current_w = word_w;
            }
        }
        if !current.is_empty() {
            lines.push(current);
        }
    }
    lines
}

fn draw_wrapped(
    pixmap: &mut Pixmap,
    fonts: &Fonts,
    text: &str,
    left: f32,
    top: f32,
    max_width: f32,
    px: f32,
    line_height: f32,
    color: Rgb,
    clip_bottom: i32,
) {
    let ascent = fonts.ascent(px);
    let lines = wrap_text(fonts, text, px, max_width.max(20.0));
    let mut y = top;
    for line in lines {
        if y + ascent > clip_bottom as f32 {
            break;
        }
        if !line.is_empty() {
            draw_text(pixmap, fonts, &line, left, y + ascent, px, color, clip_bottom);
        }
        y += line_height;
    }
}

fn draw_hover(pixmap: &mut Pixmap, fonts: &Fonts, cfg: &PanelConfig, scale: f32, copied: bool) -> HitAreas {
    let palette = cfg.palette;
    let pw = pixmap.width() as f32;
    let ph = pixmap.height() as f32;
    let clip_bottom = pixmap.height() as i32;
    pixmap.fill(palette.bg.color());

    // 轻量卡片：弱边框、无标题栏与填充按钮，正文优先。
    let border_w = (1.0 * scale).max(1.0);
    stroke_round_rect(
        pixmap,
        border_w,
        border_w,
        pw - 2.0 * border_w,
        ph - 2.0 * border_w,
        0.0,
        palette.border,
        border_w,
    );

    let pad = 14.0 * scale;
    let font_px = cfg.font_size * scale;
    let footer_text_px = (font_px * 0.86).max(10.0);
    let footer_h = font_px * 1.55;
    let footer_bottom = ph - pad * 0.55;
    let footer_top = (footer_bottom - footer_h).max(pad * 0.5);
    let sep_y = (footer_top - pad * 0.28).max(pad);
    let divider = palette.border.mix(palette.bg, 0.45);
    fill_round_rect(
        pixmap,
        pad,
        sep_y,
        (pw - 2.0 * pad).max(1.0),
        (1.0 * scale).max(1.0),
        0.0,
        divider,
    );

    let body_top = pad * 0.85;
    let body_bottom = (sep_y - pad * 0.25).max(body_top + font_px);
    let body = match &cfg.body {
        PanelBody::Hover(text) => text.as_str(),
        _ => "",
    };
    draw_wrapped(
        pixmap,
        fonts,
        body,
        pad,
        body_top,
        (pw - 2.0 * pad).max(20.0),
        font_px,
        font_px * 1.38,
        palette.fg,
        body_bottom as i32,
    );

    let baseline = footer_top + footer_h * 0.5 + footer_text_px * 0.33;
    let copy_text = "复制";
    let close_text = "关闭 (Esc)";
    let copy_w = fonts.width(copy_text, footer_text_px);
    let close_w = fonts.width(close_text, footer_text_px);
    let copy_x = pad;
    let close_x = copy_x + copy_w + 18.0 * scale;
    draw_text(pixmap, fonts, copy_text, copy_x, baseline, footer_text_px, palette.accent, clip_bottom);
    draw_text(pixmap, fonts, close_text, close_x, baseline, footer_text_px, palette.muted, clip_bottom);

    if copied {
        let status = "已复制";
        let status_w = fonts.width(status, footer_text_px);
        draw_text(
            pixmap,
            fonts,
            status,
            pw - pad - status_w,
            baseline,
            footer_text_px,
            palette.ok,
            clip_bottom,
        );
    }

    let hit_pad_x = 7.0 * scale;
    let hit_pad_y = 4.0 * scale;
    let copy_rect = HitRect {
        x: copy_x - hit_pad_x,
        y: footer_top - hit_pad_y,
        w: copy_w + 2.0 * hit_pad_x,
        h: footer_h + 2.0 * hit_pad_y,
    };
    let close_rect = HitRect {
        x: close_x - hit_pad_x,
        y: footer_top - hit_pad_y,
        w: close_w + 2.0 * hit_pad_x,
        h: footer_h + 2.0 * hit_pad_y,
    };
    HitAreas {
        copy: Some(copy_rect),
        close: Some(close_rect),
        rows: Vec::new(),
    }
}

fn draw_completions(pixmap: &mut Pixmap, fonts: &Fonts, cfg: &PanelConfig, scale: f32) -> HitAreas {
    let palette = cfg.palette;
    let pw = pixmap.width() as f32;
    let ph = pixmap.height() as f32;
    let clip_bottom = pixmap.height() as i32;
    pixmap.fill(palette.bg.color());

    let border_w = (1.0 * scale).max(1.0);
    let (prefix, items, start, selected) = match &cfg.body {
        PanelBody::Completions {
            prefix,
            items,
            start,
            selected,
            ..
        } => (prefix, items, *start, *selected),
        _ => return HitAreas::default(),
    };
    let font_px = cfg.font_size * scale;
    let row_h = cfg.font_size * 1.21 * scale;
    let char_w = fonts.advance(' ', font_px);
    let margin_x = (char_w * 0.5).ceil().min(16.0);
    let content_left = margin_x;
    let content_right = pw - margin_x;
    let mut rows = Vec::with_capacity(items.len());

    for (row, item) in items.iter().enumerate() {
        let abs_idx = start + row;
        let y = border_w + row as f32 * row_h;
        let is_selected = selected >= 0 && selected as usize == abs_idx;
        if is_selected {
            fill_round_rect(
                pixmap,
                border_w,
                y,
                (pw - 2.0 * border_w).max(1.0),
                row_h,
                0.0,
                palette.selected_bg,
            );
        }
        let baseline = y + row_h * 0.5 + font_px * 0.33;
        let note = item.note.trim();
        let note_w = if note.is_empty() {
            0.0
        } else {
            fonts.width(note, font_px)
        };
        let mut label_max = (content_right - content_left).max(20.0);
        let show_note = note_w > 0.0 && label_max - note_w - 4.0 * scale > 30.0 * scale;
        if show_note {
            label_max -= note_w + 4.0 * scale;
        }
        let label_color = if is_selected {
            palette.selected_fg
        } else if item.deprecated {
            palette.error
        } else {
            palette.fg
        };
        let label = truncate_to_width(fonts, &item.label, font_px, label_max);
        if is_selected || item.deprecated {
            draw_text(pixmap, fonts, &label, content_left, baseline, font_px, label_color, clip_bottom);
        } else {
            let mut hit_chars = 0usize;
            for (a, b) in label.chars().zip(prefix.chars()) {
                if a.eq_ignore_ascii_case(&b) {
                    hit_chars += 1;
                } else {
                    break;
                }
            }
            let prefix_len = prefix.chars().count();
            if hit_chars > 0 && hit_chars == prefix_len && hit_chars <= label.chars().count() {
                let split = label
                    .char_indices()
                    .nth(hit_chars)
                    .map(|(i, _)| i)
                    .unwrap_or(label.len());
                let (prefix_part, rest) = label.split_at(split);
                let end_x = draw_text(
                    pixmap,
                    fonts,
                    prefix_part,
                    content_left,
                    baseline,
                    font_px,
                    palette.accent,
                    clip_bottom,
                );
                draw_text(pixmap, fonts, rest, end_x, baseline, font_px, label_color, clip_bottom);
            } else {
                draw_text(pixmap, fonts, &label, content_left, baseline, font_px, label_color, clip_bottom);
            }
        }
        if item.deprecated {
            let strike_w = fonts.width(&label, font_px);
            let strike_y = (baseline - font_px * 0.30).max(y);
            fill_round_rect(
                pixmap,
                content_left,
                strike_y,
                strike_w,
                (1.0 * scale).max(1.0),
                0.0,
                if is_selected {
                    palette.selected_fg
                } else {
                    palette.error
                },
            );
        }
        if show_note {
            draw_text(
                pixmap,
                fonts,
                note,
                content_right - note_w,
                baseline,
                font_px,
                if is_selected {
                    palette.selected_fg
                } else {
                    palette.muted
                },
                clip_bottom,
            );
        }
        rows.push((
            HitRect {
                x: 0.0,
                y,
                w: pw,
                h: row_h,
            },
            abs_idx,
        ));
    }

    stroke_round_rect(
        pixmap,
        border_w * 0.5,
        border_w * 0.5,
        (pw - border_w).max(1.0),
        (ph - border_w).max(1.0),
        0.0,
        palette.border,
        border_w,
    );
    HitAreas {
        copy: None,
        close: None,
        rows,
    }
}

fn draw_panel(panel: &mut Panel, window: &Arc<Window>, fonts: &Fonts) {
    #[cfg(windows)]
    if let Some(hwnd) = window_hwnd(window) {
        native_window::no_activate(hwnd);
        native_window::hook_wndproc(hwnd);
    }

    if !panel.visible {
        return;
    }
    let Some(cfg) = panel.cfg.as_ref() else {
        return;
    };
    let size = window.inner_size();
    let width = size.width;
    let height = size.height;
    if width == 0 || height == 0 {
        return;
    }
    let Ok(context) = softbuffer::Context::new(window.clone()) else {
        return;
    };
    let Ok(mut surface) = softbuffer::Surface::new(&context, window.clone()) else {
        return;
    };
    let (Some(nw), Some(nh)) = (NonZeroU32::new(width), NonZeroU32::new(height)) else {
        return;
    };
    if surface.resize(nw, nh).is_err() {
        return;
    }
    let Ok(mut buffer) = surface.buffer_mut() else {
        return;
    };
    let Some(mut pixmap) = Pixmap::new(width, height) else {
        return;
    };
    let scale = window.scale_factor() as f32;
    let copied = panel
        .copied_until
        .map(|deadline| Instant::now() < deadline)
        .unwrap_or(false);
    let hit = match &cfg.body {
        PanelBody::Hover(_) => draw_hover(&mut pixmap, fonts, cfg, scale, copied),
        PanelBody::Completions { .. } => draw_completions(&mut pixmap, fonts, cfg, scale),
    };
    for (dst, px) in buffer.iter_mut().zip(pixmap.data().chunks_exact(4)) {
        *dst = ((px[0] as u32) << 16) | ((px[1] as u32) << 8) | (px[2] as u32);
    }
    if let Err(err) = buffer.present() {
        eprintln!("iys-hover-ui: present failed: {err}");
        return;
    }
    panel.hit = hit;
}

fn emit_event(value: Value) {
    let mut out = io::stdout();
    if let Ok(line) = serde_json::to_string(&value) {
        let _ = writeln!(out, "{line}");
        let _ = out.flush();
    }
}

impl ApplicationHandler<UserCmd> for App {
    fn resumed(&mut self, _event_loop: &ActiveEventLoop) {}

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: UserCmd) {
        let value = match event {
            UserCmd::Quit => {
                self.hide_panel(PanelKind::Hover);
                self.hide_panel(PanelKind::Completions);
                event_loop.exit();
                return;
            }
            UserCmd::Json(value) => value,
        };
        let cmd = value.get("cmd").and_then(Value::as_str).unwrap_or("");
        match cmd {
            "show" => {
                if let Some(cfg) = parse_hover(&value) {
                    self.show_panel(event_loop, PanelKind::Hover, cfg);
                }
            }
            "hide" => {
                self.hide_panel(PanelKind::Hover);
            }
            "show-completions" => {
                if let Some(cfg) = parse_completions(&value) {
                    self.show_panel(event_loop, PanelKind::Completions, cfg);
                } else {
                    self.hide_panel(PanelKind::Completions);
                }
            }
            "hide-completions" => {
                self.hide_panel(PanelKind::Completions);
            }
            "copied" => {
                let panel = &mut self.hover;
                if panel.visible {
                    panel.copied_until = Some(Instant::now() + Duration::from_millis(1600));
                    if let Some(window) = panel.window.as_ref() {
                        window.request_redraw();
                    }
                    event_loop.set_control_flow(ControlFlow::WaitUntil(
                        Instant::now() + Duration::from_millis(1600),
                    ));
                }
            }
            _ => {}
        }
    }

    fn window_event(
        &mut self,
        _event_loop: &ActiveEventLoop,
        window_id: WindowId,
        event: WindowEvent,
    ) {
        let kind = if self
            .hover
            .window
            .as_ref()
            .map(|w| w.id() == window_id)
            .unwrap_or(false)
        {
            PanelKind::Hover
        } else if self
            .completions
            .window
            .as_ref()
            .map(|w| w.id() == window_id)
            .unwrap_or(false)
        {
            PanelKind::Completions
        } else {
            return;
        };
        match event {
            WindowEvent::RedrawRequested => {
                let window = self.panel_mut_ref(kind).window.clone();
                let Some(window) = window else { return };
                let Some(fonts) = self.fonts.clone() else {
                    return;
                };
                let panel = match kind {
                    PanelKind::Hover => &mut self.hover,
                    PanelKind::Completions => &mut self.completions,
                };
                draw_panel(panel, &window, &fonts);
            }
            WindowEvent::Resized(_) => {
                if let Some(window) = self.panel_mut_ref(kind).window.clone() {
                    window.request_redraw();
                }
            }
            WindowEvent::CloseRequested => {
                self.hide_panel(kind);
            }
            WindowEvent::CursorMoved { position, .. } => {
                self.cursor = (position.x, position.y);
            }
            WindowEvent::ModifiersChanged(modifiers) => {
                self.modifiers = modifiers.state();
            }
            WindowEvent::MouseInput {
                state: ElementState::Pressed,
                button: MouseButton::Left,
                ..
            } => {
                let (cx, cy) = (self.cursor.0 as f32, self.cursor.1 as f32);
                if kind == PanelKind::Hover {
                    let panel = &mut self.hover;
                    if !panel.visible {
                        return;
                    }
                    let copy_hit = panel.hit.copy.map(|r| r.contains(cx, cy)).unwrap_or(false);
                    let close_hit = panel.hit.close.map(|r| r.contains(cx, cy)).unwrap_or(false);
                    if copy_hit {
                        panel.copied_until = Some(Instant::now() + Duration::from_millis(1600));
                        if let Some(text) = panel.cfg.as_ref().and_then(|cfg| match &cfg.body {
                            PanelBody::Hover(text) => Some(text.clone()),
                            _ => None,
                        }) {
                            let _ = text;
                        }
                        if let Some(window) = panel.window.as_ref() {
                            window.request_redraw();
                        }
                        emit_event(json!({"event": "copy"}));
                    } else if close_hit {
                        self.hide_panel(PanelKind::Hover);
                        emit_event(json!({"event": "close"}));
                    }
                } else {
                    let panel = &mut self.completions;
                    if !panel.visible {
                        return;
                    }
                    let picked = panel
                        .hit
                        .rows
                        .iter()
                        .find(|(rect, _)| rect.contains(cx, cy))
                        .map(|(_, idx)| *idx);
                    if let Some(index) = picked {
                        emit_event(json!({"event": "pick", "index": index}));
                    }
                }
            }
            WindowEvent::KeyboardInput { event, .. } => {
                if event.state != ElementState::Pressed {
                    return;
                }
                match &event.logical_key {
                    Key::Named(NamedKey::Escape) => {
                        self.hide_panel(kind);
                        match kind {
                            PanelKind::Hover => emit_event(json!({"event": "close"})),
                            PanelKind::Completions => {
                                emit_event(json!({"event": "close", "target": "completions"}))
                            }
                        }
                    }
                    Key::Character(ch)
                        if self.modifiers.control_key()
                            && kind == PanelKind::Hover
                            && ch.as_str().eq_ignore_ascii_case("c") =>
                    {
                        let panel = &mut self.hover;
                        if panel.visible {
                            panel.copied_until =
                                Some(Instant::now() + Duration::from_millis(1600));
                            if let Some(window) = panel.window.as_ref() {
                                window.request_redraw();
                            }
                            emit_event(json!({"event": "copy"}));
                        }
                    }
                    _ => {}
                }
            }
            WindowEvent::Destroyed => {
                let panel = match kind {
                    PanelKind::Hover => &mut self.hover,
                    PanelKind::Completions => &mut self.completions,
                };
                panel.window = None;
                panel.visible = false;
                panel.hit = HitAreas::default();
            }
            _ => {}
        }
    }

    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        let now = Instant::now();
        let mut next_deadline: Option<Instant> = None;
        for panel in [&mut self.hover, &mut self.completions] {
            if let Some(deadline) = panel.copied_until {
                if now >= deadline {
                    panel.copied_until = None;
                    if let Some(window) = panel.window.as_ref() {
                        window.request_redraw();
                    }
                } else {
                    next_deadline = Some(match next_deadline {
                        Some(existing) => existing.min(deadline),
                        None => deadline,
                    });
                }
            }
        }
        if let Some(deadline) = next_deadline {
            event_loop.set_control_flow(ControlFlow::WaitUntil(deadline));
        } else {
            event_loop.set_control_flow(ControlFlow::Wait);
        }
    }
}

fn main() {
    let event_loop = match EventLoop::<UserCmd>::with_user_event().build() {
        Ok(event_loop) => event_loop,
        Err(err) => {
            eprintln!("iys-hover-ui: event loop: {err}");
            std::process::exit(1);
        }
    };
    let proxy = event_loop.create_proxy();
    std::thread::spawn(move || {
        let stdin = io::stdin();
        for line in stdin.lock().lines() {
            let Ok(line) = line else { break };
            let line = line.trim();
            if line.is_empty() {
                continue;
            }
            match parse_line(line) {
                Some(cmd) => {
                    if proxy.send_event(cmd).is_err() {
                        break;
                    }
                }
                None => eprintln!("iys-hover-ui: invalid JSON command"),
            }
        }
        let _ = proxy.send_event(UserCmd::Quit);
    });
    let mut app = App::new();
    if let Err(err) = event_loop.run_app(&mut app) {
        eprintln!("iys-hover-ui: {err}");
        std::process::exit(1);
    }
}
