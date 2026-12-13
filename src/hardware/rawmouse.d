module hardware.rawmouse;

/*
 * Several pointing devices, read separately, for multi-mouse mode.
 * Only hardware.mouse should use this module.
 *
 * Windows: Raw Input (WM_INPUT). Allegro 5.2 doesn't register raw mouse input
 * itself, but its window procedure adds every WM_INPUT delta to its single
 * global mouse. We register for raw input ourselves and install a window
 * callback that runs before Allegro's handling and swallows WM_INPUT, else
 * all mice would also move Allegro's mouse.
 *
 * The callback runs on Allegro's window thread, which the D runtime doesn't
 * know. Thus, the callback is nothrow @nogc, allocates nothing, and shares
 * its state with the main thread only under _cs.
 *
 * Devices appear in discovery order (slot 0 = first device that sent input).
 * Handle null is a valid device: precision touchpads and injected input
 * arrive with handle null.
 *
 * Other platforms: Stubs that never report any device.
 */

enum maxRawMice = 16;
enum rawMouseButtons = 5; // 0 = left, 1 = right, 2 = middle, 3, 4 = extras

/*
 * What one device did since the previous rawMouseTake(). The counters let us
 * see a click that started and ended between two main-loop ticks.
 */
struct RawMouseInput {
    bool used; // this slot has seen a device
    const(void)* handle; // Windows device handle, may be null for touchpads
    int events; // WM_INPUT messages
    int dx, dy; // unaccelerated device counts
    int wheel; // in units of WHEEL_DELTA/120, > 0 means away from the user
    int hwheel; // horizontal wheel, same units, > 0 means to the right
    int ctrlWheel; // like wheel, but while Ctrl was down: touchpad pinch
    int[rawMouseButtons] presses;
    int[rawMouseButtons] releases;
    uint held; // bit b is set iff button b is down right now
}

struct RawMouseName {
    string name; // short, for the log: "VID:PID product"
    string path; // stable across reconnects, unlike the handle; may be ""
    string vidPid; // "046D:C52B", or "" if unknown
    string product; // from the HID driver, may be ""
    bool nullHandle; // touchpad or injected input, see module comment
}

version (Windows) {

import core.sys.windows.windows;

import allegro5.allegro;
import file.log;

/*
 * Allegro's Windows-only API, not bound by DAllegro5. From
 * allegro5 5.2.11 include/allegro5/allegro_windows.h.
 */
private extern (C) nothrow @nogc {
    alias AlWinCallback = bool function(ALLEGRO_DISPLAY* display, UINT msg,
        WPARAM wparam, LPARAM lparam, LRESULT* result, void* userdata);
    HWND al_get_win_window_handle(ALLEGRO_DISPLAY* display);
    bool al_win_add_window_callback(ALLEGRO_DISPLAY* display,
        AlWinCallback callback, void* userdata);
    bool al_win_remove_window_callback(ALLEGRO_DISPLAY* display,
        AlWinCallback callback, void* userdata);
}

void rawMouseInstall(ALLEGRO_DISPLAY* display)
{
    assert (display);
    rawMouseRemove();
    if (! _csReady) {
        InitializeCriticalSection(&_cs);
        _csReady = true;
    }
    _display = display;
    _hwnd = al_get_win_window_handle(display);
    _callbackInstalled = al_win_add_window_callback(
        display, &rawMouseCallback, null);

    // No RIDEV_NOLEGACY: That would kill Allegro's mouse events and added
    // latency in tests. No RIDEV_INPUTSINK: We don't want input while
    // in the background; we release held buttons on focus loss instead.
    RAWINPUTDEVICE rid;
    rid.usUsagePage = 0x01; // generic desktop
    rid.usUsage = 0x02; // mouse
    rid.dwFlags = 0;
    rid.hwndTarget = _hwnd;
    _registered = RegisterRawInputDevices(&rid, 1, RAWINPUTDEVICE.sizeof)
        != FALSE;
    logf("Multimouse: HWND %s: window callback %s, raw input %s (error %d)",
        cast(void*) _hwnd,
        _callbackInstalled ? "installed" : "FAILED",
        _registered ? "registered" : "NOT registered",
        _registered ? 0 : GetLastError());
}

// Call this before the display is destroyed. A new display gets a new HWND.
// Leaving multi-mouse mode at runtime calls this, too.
void rawMouseRemove()
{
    // Nobody will read the button-up messages after this. Otherwise, a
    // device would come back with a held button when we install again.
    releaseAllButtons();
    if (_callbackInstalled) {
        al_win_remove_window_callback(_display, &rawMouseCallback, null);
        _callbackInstalled = false;
    }
    if (_registered) {
        RAWINPUTDEVICE rid;
        rid.usUsagePage = 0x01;
        rid.usUsage = 0x02;
        rid.dwFlags = RIDEV_REMOVE;
        rid.hwndTarget = null;
        RegisterRawInputDevices(&rid, 1, RAWINPUTDEVICE.sizeof);
        _registered = false;
    }
    if (_display) {
        logf("Multimouse: HWND %s: callback and raw input removed",
            cast(void*) _hwnd);
    }
    rawMouseConfineSystemCursor(false);
    _display = null;
    _hwnd = null;
}

// Copy all devices into (into), then reset the counters (not the held state).
void rawMouseTake(ref RawMouseInput[maxRawMice] into) nothrow @nogc
{
    if (! _csReady) {
        into[] = RawMouseInput.init;
        return;
    }
    EnterCriticalSection(&_cs);
    scope (exit) LeaveCriticalSection(&_cs);
    foreach (i, ref dev; _devs) {
        into[i] = dev.input;
        const(void)* handle = dev.input.handle;
        immutable held = dev.input.held;
        dev.input = RawMouseInput.init;
        dev.input.used = into[i].used;
        dev.input.handle = handle;
        dev.input.held = held;
    }
}

RawMouseName rawMouseName(const(void)* handle)
{
    import std.format;
    RawMouseName ret;
    if (handle is null) {
        ret.name = "handle 0 (touchpad or injected)";
        ret.nullHandle = true;
        return ret;
    }
    ret.path = devicePath(cast(HANDLE) handle);
    if (ret.path == "") {
        ret.name = format!"handle %s (no path)"(handle);
        return ret;
    }
    ret.vidPid = vidPid(ret.path);
    ret.product = hidProductString(ret.path);
    ret.name = format!"%s %s"(ret.vidPid,
        ret.product.length ? ret.product : "(no name)");
    return ret;
}

bool rawMouseInstalled() nothrow @nogc
{
    return _callbackInstalled || _registered;
}

/*
 * The handles of all pointing devices that Windows knows now, whether they
 * have sent input or not. This lets us find remembered devices before
 * anybody touches them. The touchpad's null handle isn't in this list.
 */
const(void)*[] rawMouseListPresent()
{
    UINT n = 0;
    if (GetRawInputDeviceList(null, &n, RAWINPUTDEVICELIST.sizeof)
        == cast(UINT) -1 || n == 0)
        return null;
    auto list = new RAWINPUTDEVICELIST[n];
    immutable got = GetRawInputDeviceList(list.ptr, &n,
        RAWINPUTDEVICELIST.sizeof);
    if (got == cast(UINT) -1)
        return null;
    const(void)*[] ret;
    foreach (const ref d; list[0 .. got])
        if (d.dwType == RIM_TYPEMOUSE)
            ret ~= cast(const(void)*) d.hDevice;
    return ret;
}

/*
 * The slot (index for rawMouseTake) of the device with this handle.
 * Adds the device as if it had sent input, but without any input.
 * Returns -1 if all slots are taken.
 */
int rawMouseSlotOf(const(void)* handle)
{
    if (! _csReady) {
        InitializeCriticalSection(&_cs);
        _csReady = true;
    }
    EnterCriticalSection(&_cs);
    scope (exit) LeaveCriticalSection(&_cs);
    Dev* d = findOrAddDev(cast(HANDLE) handle);
    return d is null ? -1 : cast(int) (d - &_devs[0]);
}

bool rawMouseWindowIsForeground() nothrow @nogc
{
    return _hwnd !is null && GetForegroundWindow() == _hwnd;
}

/*
 * Multi-mouse mode reads only raw deltas, but the system cursor still moves
 * by the sum of all mice. We confine it to our client area with ClipCursor:
 * Unlike warping it back to the window center once per tick, nothing can
 * escape between two ticks, and no extra Allegro warp events arise. We
 * release it when we lose the foreground, when the display goes away, and at
 * process exit. Windows releases the clip itself when another window comes
 * to the foreground, e.g., after Alt+Tab or when our process dies.
 */
void rawMouseConfineSystemCursor(in bool confine) nothrow @nogc
{
    if (confine && _hwnd) {
        RECT r;
        if (! GetClientRect(_hwnd, &r))
            return;
        POINT tl = POINT(r.left, r.top);
        POINT br = POINT(r.right, r.bottom);
        ClientToScreen(_hwnd, &tl);
        ClientToScreen(_hwnd, &br);
        r = RECT(tl.x, tl.y, br.x, br.y);
        ClipCursor(&r);
        if (! _confined) {
            _confined = true;
            if (! _atexitRegistered) {
                import core.stdc.stdlib : atexit;
                atexit(&releaseClipAtExit);
                _atexitRegistered = true;
            }
        }
    }
    else if (_confined) {
        ClipCursor(null);
        _confined = false;
    }
}

bool rawMouseSystemCursorConfined() nothrow @nogc { return _confined; }

/*
 * Any mouse mode. The system cursor in client coordinates of (display), and
 * whether Windows draws a cursor right now. Returns false if unknown.
 */
bool systemCursorInWindow(ALLEGRO_DISPLAY* display,
    out int x, out int y, out bool drawn) nothrow @nogc
{
    POINT p;
    if (! GetCursorPos(&p))
        return false;
    ScreenToClient(al_get_win_window_handle(display), &p);
    x = p.x;
    y = p.y;
    CURSORINFO ci;
    ci.cbSize = CURSORINFO.sizeof;
    drawn = GetCursorInfo(&ci) && (ci.flags & CURSOR_SHOWING)
        && ci.hCursor !is null;
    return true;
}

// Diagnostics for --mouse-log: DPI awareness, window and monitor geometry.
string displayDiag(ALLEGRO_DISPLAY* display)
{
    import std.format;
    HWND hwnd = al_get_win_window_handle(display);
    alias GetCtx = extern (Windows) HANDLE function() nothrow @nogc;
    alias CtxToAw = extern (Windows) int function(HANDLE) nothrow @nogc;
    alias DpiForWin = extern (Windows) UINT function(HWND) nothrow @nogc;
    HMODULE u32 = GetModuleHandleA("user32.dll");
    auto getCtx = cast(GetCtx) GetProcAddress(u32,
        "GetThreadDpiAwarenessContext");
    auto ctxToAw = cast(CtxToAw) GetProcAddress(u32,
        "GetAwarenessFromDpiAwarenessContext");
    auto dpiForWin = cast(DpiForWin) GetProcAddress(u32, "GetDpiForWindow");
    immutable aw = getCtx && ctxToAw ? ctxToAw(getCtx()) : -1;
    immutable dpi = dpiForWin ? dpiForWin(hwnd) : 0;
    RECT cr, wr;
    GetClientRect(hwnd, &cr);
    GetWindowRect(hwnd, &wr);
    POINT tl = POINT(0, 0);
    ClientToScreen(hwnd, &tl);
    MONITORINFO mi;
    mi.cbSize = MONITORINFO.sizeof;
    GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi);
    return format!("DPI awareness %d (0 unaware, 1 system, 2 per monitor),"
        ~ " window DPI %d (%d %%), client %dx%d at screen %d/%d,"
        ~ " window rect %d/%d-%d/%d, monitor %d/%d-%d/%d")(
        aw, dpi, dpi * 100 / 96, cr.right, cr.bottom, tl.x, tl.y,
        wr.left, wr.top, wr.right, wr.bottom,
        mi.rcMonitor.left, mi.rcMonitor.top,
        mi.rcMonitor.right, mi.rcMonitor.bottom);
}

/*
 * Allegro's borderless fullscreen window can come out too short and shifted
 * upwards by a title bar's height on a monitor that isn't the primary one or
 * that has other scaling than the primary one. Make the window cover exactly
 * its monitor. Returns true if the window had to be moved.
 */
bool fitFullscreenWindowToMonitor(ALLEGRO_DISPLAY* display,
    in int x1, in int y1, in int x2, in int y2) nothrow @nogc
{
    HWND hwnd = al_get_win_window_handle(display);
    RECT wr;
    GetWindowRect(hwnd, &wr);
    if (wr.left == x1 && wr.top == y1 && wr.right == x2 && wr.bottom == y2)
        return false;
    SetWindowPos(hwnd, null, x1, y1, x2 - x1, y2 - y1,
        SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
    return true;
}

///////////////////////////////////////////////////////////////////////////////
private: ///////////////////////////////////////////////////////////// :private
///////////////////////////////////////////////////////////////////////////////

struct Dev {
    RawMouseInput input;
    bool hasAbs; // for absolute devices (tablets, remote desktop)
    int lastAbsX, lastAbsY;
}

__gshared {
    CRITICAL_SECTION _cs; // guards _devs
    bool _csReady;
    Dev[maxRawMice] _devs;
}

// Main thread only.
ALLEGRO_DISPLAY* _display;
HWND _hwnd;
bool _callbackInstalled;
bool _registered;
__gshared bool _confined;
bool _atexitRegistered;

extern (C) void releaseClipAtExit() nothrow @nogc
{
    if (_confined)
        ClipCursor(null);
}

extern (C) bool rawMouseCallback(ALLEGRO_DISPLAY* display, UINT msg,
    WPARAM wp, LPARAM lp, LRESULT* result, void* userdata) nothrow @nogc
{
    if (msg == WM_INPUT) {
        handleRawInput(cast(HRAWINPUT) lp);
        // Swallow: Allegro must not add this to its global mouse.
        // DefWindowProc does the cleanup that MSDN asks for.
        *result = DefWindowProcW(al_get_win_window_handle(display),
            msg, wp, lp);
        return true;
    }
    if (msg == WM_KILLFOCUS || msg == WM_ACTIVATEAPP && wp == FALSE) {
        // Without RIDEV_INPUTSINK, we won't see the button-up messages.
        releaseAllButtons();
    }
    return false; // Allegro handles everything else as usual
}

void handleRawInput(HRAWINPUT hri) nothrow @nogc
{
    RAWINPUT raw;
    UINT size = RAWINPUT.sizeof;
    immutable got = GetRawInputData(hri, RID_INPUT, &raw, &size,
        RAWINPUTHEADER.sizeof);
    if (got == cast(UINT) -1 || got == 0
        || raw.header.dwType != RIM_TYPEMOUSE)
        return;

    EnterCriticalSection(&_cs);
    scope (exit) LeaveCriticalSection(&_cs);
    Dev* d = findOrAddDev(raw.header.hDevice);
    if (! d)
        return;
    const RAWMOUSE* m = &raw.data.mouse;
    ++d.input.events;
    if (m.usFlags & MOUSE_MOVE_ABSOLUTE) {
        // 0 .. 65535 over the (virtual) screen. Turn into pixel deltas.
        immutable bool virt = (m.usFlags & MOUSE_VIRTUAL_DESKTOP) != 0;
        immutable long w = GetSystemMetrics(virt ? SM_CXVIRTUALSCREEN
                                                 : SM_CXSCREEN);
        immutable long h = GetSystemMetrics(virt ? SM_CYVIRTUALSCREEN
                                                 : SM_CYSCREEN);
        immutable int x = cast(int) (m.lLastX * w / 65_535);
        immutable int y = cast(int) (m.lLastY * h / 65_535);
        if (d.hasAbs) {
            d.input.dx += x - d.lastAbsX;
            d.input.dy += y - d.lastAbsY;
        }
        d.hasAbs = true;
        d.lastAbsX = x;
        d.lastAbsY = y;
    }
    else {
        d.input.dx += m.lLastX;
        d.input.dy += m.lLastY;
    }
    immutable uint bf = m.usButtonFlags;
    foreach (b; 0 .. rawMouseButtons) {
        // RI_MOUSE_BUTTON_n_DOWN == 1 << 2n, ..._UP == 2 << 2n
        if (bf & (1 << (2 * b))) {
            ++d.input.presses[b];
            d.input.held |= 1u << b;
        }
        if (bf & (2 << (2 * b))) {
            ++d.input.releases[b];
            d.input.held &= ~(1u << b);
        }
    }
    // A precision touchpad sends two-finger scrolling as small wheel and
    // horizontal-wheel steps, and a pinch as wheel steps with Ctrl down.
    enum RI_MOUSE_HWHEEL_ = 0x0800; // not in every druntime
    if (bf & RI_MOUSE_WHEEL) {
        if (GetKeyState(VK_CONTROL) < 0)
            d.input.ctrlWheel += cast(short) m.usButtonData;
        else
            d.input.wheel += cast(short) m.usButtonData;
    }
    if (bf & RI_MOUSE_HWHEEL_)
        d.input.hwheel += cast(short) m.usButtonData;
}

Dev* findOrAddDev(HANDLE h) nothrow @nogc
{
    foreach (ref d; _devs)
        if (d.input.used && d.input.handle == h)
            return &d;
    foreach (ref d; _devs)
        if (! d.input.used) {
            d = Dev.init;
            d.input.used = true;
            d.input.handle = h;
            return &d;
        }
    return null; // too many devices, ignore the newest
}

void releaseAllButtons() nothrow @nogc
{
    if (! _csReady)
        return;
    EnterCriticalSection(&_cs);
    scope (exit) LeaveCriticalSection(&_cs);
    foreach (ref d; _devs)
        foreach (b; 0 .. rawMouseButtons)
            if (d.input.held & (1u << b)) {
                ++d.input.releases[b];
                d.input.held &= ~(1u << b);
            }
}

string devicePath(HANDLE h)
{
    import std.utf;
    UINT len = 0;
    GetRawInputDeviceInfoW(h, RIDI_DEVICENAME, null, &len);
    if (len == 0)
        return "";
    auto buf = new wchar[len + 1];
    if (GetRawInputDeviceInfoW(h, RIDI_DEVICENAME, buf.ptr, &len)
        == cast(UINT) -1)
        return "";
    try return toUTF8(untilNull(buf));
    catch (Exception)
        return "";
}

// VID/PID from USB ("VID_046D&PID_C52B") or Bluetooth ("VID&0002046d_PID&b023")
string vidPid(string path)
{
    import std.algorithm;
    import std.string;
    string up = path.toUpper;
    string grab(string key) {
        foreach (k; [key ~ "_", key ~ "&"]) {
            auto i = up.indexOf(k);
            if (i < 0)
                continue;
            i += k.length;
            size_t j = i;
            while (j < up.length && "0123456789ABCDEF".canFind(up[j]))
                ++j;
            if (j > i)
                return up[(j - i > 4 ? j - 4 : i) .. j];
        }
        return "????";
    }
    return grab("VID") ~ ":" ~ grab("PID");
}

string hidProductString(string path)
{
    import std.utf;
    alias HidStrFn = extern (Windows) BOOLEAN function(HANDLE, PVOID, ULONG)
        nothrow @nogc;
    static HMODULE hid;
    if (! hid)
        hid = LoadLibraryW("hid.dll"w.ptr);
    if (! hid)
        return "";
    auto fn = cast(HidStrFn) GetProcAddress(hid, "HidD_GetProductString");
    if (! fn)
        return "";
    auto f = CreateFileW(path.toUTF16z, 0, FILE_SHARE_READ | FILE_SHARE_WRITE,
        null, OPEN_EXISTING, 0, null);
    if (f == INVALID_HANDLE_VALUE)
        return "";
    scope (exit)
        CloseHandle(f);
    wchar[128] w = 0;
    if (! fn(f, w.ptr, w.sizeof - 2))
        return "";
    try return toUTF8(untilNull(w[]));
    catch (Exception)
        return "";
}

inout(wchar)[] untilNull(inout(wchar)[] s) pure nothrow @safe @nogc
{
    foreach (i, c; s)
        if (c == 0)
            return s[0 .. i];
    return s;
}

///////////////////////////////////////////////////////////////////////////////

} // end version (Windows)
else {

import allegro5.allegro;

void rawMouseInstall(ALLEGRO_DISPLAY*)
{
    import file.log;
    log("Multimouse: Raw mouse input is only implemented on Windows.");
}

void rawMouseRemove() { }

void rawMouseTake(ref RawMouseInput[maxRawMice] into) nothrow @nogc
{
    into[] = RawMouseInput.init;
}

RawMouseName rawMouseName(const(void)*) { return RawMouseName(); }
bool rawMouseInstalled() nothrow @nogc { return false; }
const(void)*[] rawMouseListPresent() { return null; }
int rawMouseSlotOf(const(void)*) { return -1; }
bool rawMouseWindowIsForeground() nothrow @nogc { return false; }
void rawMouseConfineSystemCursor(in bool) nothrow @nogc { }
bool rawMouseSystemCursorConfined() nothrow @nogc { return false; }

bool systemCursorInWindow(ALLEGRO_DISPLAY*, out int x, out int y,
    out bool drawn) nothrow @nogc { return false; }
string displayDiag(ALLEGRO_DISPLAY*) { return "no diagnostics on this OS"; }
bool fitFullscreenWindowToMonitor(ALLEGRO_DISPLAY*, in int, in int, in int, in int)
    nothrow @nogc { return false; }
}
