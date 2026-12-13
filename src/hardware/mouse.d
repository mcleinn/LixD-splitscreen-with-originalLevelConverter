module hardware.mouse;

/*
 * The mouse state lives per player. All public reading functions read the
 * current player's state. Normally, there is exactly one player, fed by
 * Allegro's mouse events.
 *
 * Multi-mouse mode (--multimouse) has several players, each fed by its own
 * pointing device via hardware.rawmouse; Allegro's mouse events are then
 * ignored because they are the sum of all devices. Choose the player with
 * selectMousePlayer(i), run that player's logic, then choose the next.
 * calc() leaves player 0 selected.
 */

import std.algorithm : clamp, max, min;
import std.math; // abs

import basics.alleg5;
import basics.globals;
import basics.rect;
import file.key.key;
import file.log;
import opt = file.option.allopts;
import hardware.display;
import hardware.keyhist;
import hardware.rawmouse;

enum maxMousePlayers = 4;

nothrow @safe @nogc {
    int   mouseX()        { return _cur.own.x; }
    int   mouseY()        { return _cur.own.y; }
    Point mouseOnScreen() { return _cur.own; }
    Point mouseMickey()   { return _cur.mickey / mouseStandardDivisor; }

    bool mouseClickLeft()     { return _mbHist[1].wasTapped; }
    bool mouseClickRight()    { return _mbHist[2].wasTapped; }
    int  mouseHeldLeft()      { return _mbHist[1].isHeldForAlticks; }
    int  mouseHeldRight()     { return _mbHist[2].isHeldForAlticks; }
    bool mouseHeldLongLeft()  { return _mbHist[1].isHeldForAlticks > _dSpeed; }
    bool mouseHeldLongRight() { return _mbHist[2].isHeldForAlticks > _dSpeed; }
    int  mouseReleaseLeft()   { return _mbHist[1].wasReleased; }
    int  mouseReleaseRight()  { return _mbHist[2].wasReleased; }
    int  mouseWheelNotches()  { return _cur.wheelNotches; }
    // Multi-mouse touchpads: two-finger scrolling, in screen pixels, this
    // tick. (0, 0) for wheel mice, their wheel zooms via the wheel keys.
    Point mouseScrollWheel()  { return _cur.scrollWheel; }

    bool hardwareMouseInsideWindow() { return _trapMouse; }

    bool multiMouse() { return _multi; }
    int numMousePlayers() { return _numPlayers; }
    int currentMousePlayer() { return _curIdx; }
    Point mousePlayerOnScreen(in int player) { return _players[player].own; }

    void selectMousePlayer(in int player)
    in { assert (player >= 0 && player < _numPlayers); }
    do { _curIdx = player; }
}

void trapMouse(bool b) { _trapMouse = b; }

/*
 * Call before initialize(), i.e., before the first display exists.
 * speedPercents[i] scales player i's raw device counts on top of the
 * mouse speed option. Missing entries mean 100.
 */
void enableMultiMouse(in int numPlayers, in int[] speedPercents)
in { assert (numPlayers >= 1 && numPlayers <= maxMousePlayers); }
do {
    _multi = true;
    _numPlayers = numPlayers;
    foreach (i, ref p; _players[0 .. _numPlayers]) {
        p.speedPercent = i < speedPercents.length ? speedPercents[i] : 100;
        p.rawSlot = -1;
    }
    logf("Multimouse: enabled with %d players, speed percents %s",
        _numPlayers, speedPercents);
    _permanent = true;
}

/*
 * Local battle from the menus: Multi-mouse mode only while the players need
 * it. Unlike enableMultiMouse(), call these while the display exists.
 * Devices go to players only via claimDevice(), never by order of input.
 *
 * After --multimouse, the mode stays on, and stopMultiMouse() only
 * goes back to assigning devices by order of input.
 */
bool multiMouseAvailable() pure nothrow @safe @nogc
{
    version (Windows) return true;
    else return false;
}

void startMultiMouse(in int numPlayers)
in { assert (numPlayers >= 1 && numPlayers <= maxMousePlayers); }
do {
    _autoAssign = false;
    if (! _multi) {
        _multi = true;
        _numPlayers = 1;
        foreach (ref p; _players[1 .. $]) {
            p = MouseState.init;
        }
        _players[0].rawSlot = -1;
        resetButtonsAndMotion(_players[0]);
        // Synthetic input ignores the devices, but we still install raw
        // input: The self-test should cover installing and removing it.
        // Raw input alone neither hides nor confines the system cursor.
        rawMouseInstall(theA5display);
        rawMouseTake(_raw); // forget whatever happened before
        drainAllegroMouseEvents();
        logf("Multimouse: started at runtime for up to %d players",
            numPlayers);
    }
    setNumMousePlayers(numPlayers);
}

void stopMultiMouse()
{
    if (! _multi) {
        return;
    }
    if (_permanent) {
        _autoAssign = true;
        return;
    }
    rawMouseRemove(); // also releases ClipCursor
    _multi = false;
    _numPlayers = 1;
    _curIdx = 0;
    _unclaimedClicks = null;
    foreach (ref p; _players[1 .. $]) {
        p = MouseState.init;
    }
    // Player 0 becomes the single mouse. Keep where its cursor was, but
    // forget its device and anything held: The next button-up would come
    // through Allegro, which never saw the button-down.
    with (_players[0]) {
        rawSlot = -1;
        speedPercent = 100;
        areaIsWholeDisplay = true;
    }
    resetButtonsAndMotion(_players[0]);
    drainAllegroMouseEvents();
    if (theA5display) {
        // As after initialize(): We're the foreground window, thus trap.
        // The hidden system cursor goes to player 0's cursor, as in
        // handleTrappedMouse(), not to an unrelated spot.
        _trapMouse = hardware.display.displayActive;
        if (_synthetic) {
            al_show_mouse_cursor(theA5display);
        }
        else if (_trapMouse) {
            al_hide_mouse_cursor(theA5display);
            warpSystemCursor(Point(-1, -1), _players[0].own);
        }
        else {
            al_show_mouse_cursor(theA5display);
        }
    }
    logf("Multimouse: stopped, back to the single system mouse"
        ~ " (raw input installed: %s, cursor confined: %s)",
        rawMouseInstalled, rawMouseSystemCursorConfined);
}

/*
 * More players get no device and a cursor near the center. Fewer players:
 * The dropped players lose their devices.
 */
void setNumMousePlayers(in int numPlayers)
in {
    assert (_multi);
    assert (numPlayers >= 1 && numPlayers <= maxMousePlayers);
}
do {
    foreach (int i; _numPlayers .. numPlayers) {
        _players[i] = MouseState.init;
        if (theA5display) {
            _players[i].own = defaultPosition(i);
            _players[i].freezeRevert = _players[i].own;
        }
    }
    foreach (ref p; _players[numPlayers .. $]) {
        p.rawSlot = -1;
    }
    _numPlayers = numPlayers;
    _curIdx = 0;
}

/*
 * Multi-mouse mode: The devices (slots) that clicked with the left button
 * during this tick, but that belong to no player.
 */
const(int)[] unclaimedDeviceClicks() nothrow @safe @nogc
{
    return _unclaimedClicks;
}

// (slot) from unclaimedDeviceClicks() or rawDeviceSlotByKey().
void claimDevice(in int player, in int slot)
in {
    assert (_multi);
    assert (player >= 0 && player < _numPlayers);
    assert (slot >= 0 && slot < maxRawMice);
}
do {
    foreach (int i; 0 .. _numPlayers) {
        if (_players[i].rawSlot == slot && i != player) {
            unclaimDevice(i);
        }
    }
    MouseState* p = &_players[player];
    p.rawSlot = slot;
    // The claiming click shouldn't also click into the GUI.
    resetButtonsAndMotion(*p);
    p.own = defaultPosition(player);
    p.freezeRevert = p.own;
    logf("Multimouse: player %d claims device %d: %s",
        player + 1, slot, _rawNames[slot].name);
}

void unclaimDevice(in int player)
in { assert (player >= 0 && player < _numPlayers); }
do {
    MouseState* p = &_players[player];
    if (p.rawSlot >= 0) {
        logf("Multimouse: player %d releases device %d", player + 1,
            p.rawSlot);
    }
    p.rawSlot = -1;
    resetButtonsAndMotion(*p);
}

// Outside multi-mouse mode, the single mouse is everybody's device.
bool mousePlayerHasDevice(in int player) nothrow @safe @nogc
{
    return ! _multi || _players[player].rawSlot >= 0;
}

int mousePlayerDevice(in int player) nothrow @safe @nogc
{
    return _players[player].rawSlot;
}

int mousePlayerSpeedPercent(in int player) nothrow @safe @nogc
{
    return _players[player].speedPercent;
}

void setMousePlayerSpeedPercent(in int player, in int percent)
    nothrow @safe @nogc
{
    _players[player].speedPercent = max(minSpeedPercent,
        min(maxSpeedPercent, percent));
}

enum minSpeedPercent = 20;
enum maxSpeedPercent = 500;

/*
 * Stable name of a device to remember it in the options. Windows gives a
 * new handle to a reconnected device, but it keeps the device path.
 * Touchpads send with the null handle, which has no path; it gets its own
 * key. Returns "" for devices that we can't recognize again.
 */
enum string rawDeviceKeyNullHandle = "touchpad-or-pen-without-device-handle";

string rawDeviceKey(in int slot)
{
    const n = _rawNames[slot];
    return n.nullHandle ? rawDeviceKeyNullHandle : n.path;
}

RawMouseName rawDeviceInfo(in int slot) { return _rawNames[slot]; }

/*
 * The slot for a remembered device if it is connected now, else -1.
 * The touchpad's null handle counts as connected: Windows can't list it.
 */
int rawDeviceSlotByKey(in string key)
{
    if (key == "" || ! _multi) {
        return -1;
    }
    if (_synthetic) {
        foreach (int id; 0 .. numSyntheticDevices) {
            if (key == syntheticDeviceName(id).path) {
                rememberSyntheticDevice(id);
                return id;
            }
        }
        return -1; // The real devices shouldn't join a self-test.
    }
    const(void)* found = null;
    if (key != rawDeviceKeyNullHandle) {
        bool any = false;
        foreach (handle; rawMouseListPresent()) {
            if (rawMouseName(handle).path == key) {
                found = handle;
                any = true;
                break;
            }
        }
        if (! any) {
            return -1;
        }
    }
    immutable slot = rawMouseSlotOf(found);
    if (slot >= 0) {
        _rawNames[slot] = rawMouseName(found);
        _rawKnown[slot] = true;
    }
    return slot;
}

/*
 * Confine player's cursor to (area), in display coordinates. Default is the
 * whole display. Resetting the display resets this to the default.
 * A cursor outside (area) jumps to its center: Clamping it to the nearest
 * edge would start edge scrolling there.
 */
void setMousePlayerArea(in int player, in Rect area) nothrow @safe @nogc
{
    MouseState* p = &_players[player];
    p.area = area;
    p.areaIsWholeDisplay = false;
    if (p.own.x < area.x || p.own.x >= area.x + area.xl
        || p.own.y < area.y || p.own.y >= area.y + area.yl
    ) {
        p.own = Point(area.x + area.xl / 2, area.y + area.yl / 2);
        p.freezeRevert = p.own;
    }
}

void setMousePlayerAreaToWholeDisplay(in int player) nothrow @safe @nogc
{
    _players[player].areaIsWholeDisplay = true;
}

// The current player's cursor stays inside this rectangle.
Rect mouseArea()
{
    return _cur.areaIsWholeDisplay ? Rect(0, 0, xl, yl) : _cur.area;
}

/*
 * Developer self-test only (--splitscreen-selftest): Ignore all pointing
 * devices, don't hide or confine the system cursor, and let the test feed
 * the players with injectSyntheticMouse(). Call before initialize().
 */
void enableSyntheticMouseInput()
{
    _synthetic = true;
    logf("Multimouse: synthetic input for the self-test, devices ignored");
}

/*
 * Self-test only. Call after calc(): Move the player's cursor to (pos), as
 * if a device had moved it there during this tick, and set buttons 1 (left)
 * and 2 (right) to the given held state, tapping/releasing as needed.
 */
void injectSyntheticMouse(in int player, in Point pos,
    in bool leftHeld, in bool rightHeld)
in { assert (_synthetic); }
do { with (_players[player]) {
    immutable Rect r = areaIsWholeDisplay ? Rect(0, 0, xl, yl) : area;
    immutable Point clamped = Point(
        max(r.x, min(r.x + r.xl - 1, pos.x)),
        max(r.y, min(r.y + r.yl - 1, pos.y)));
    mickey = (clamped - own) * mouseStandardDivisor;
    freezeRevert = own;
    own = clamped;
    foreach (b, held; [leftHeld, rightHeld]) {
        KeyHistory* h = &mbHist[b + 1];
        if (held && h.isHeldForAlticks == 0) {
            h.wasTapped = true;
            h.isHeldForAlticks = 1;
        }
        else if (! held && h.isHeldForAlticks > 0) {
            h.wasReleased = true;
            h.isHeldForAlticks = 0;
        }
    }
}}

/*
 * Wheel mice (and everything outside multi-mouse mode): The wheel zooms,
 * 120 raw units per notch, as always. Ctrl doesn't matter.
 *
 * Touchpads (multi-mouse devices with the null handle, see rawmouse.d):
 * Two-finger scrolling arrives as many small wheel/hwheel steps and scrolls
 * the map. A pinch arrives as wheel steps with Ctrl down and zooms, but needs
 * twice the travel per zoom step, and a change of direction drops the
 * leftover, thus a pinch back undoes a pinch.
 * Raw units: > 0 means wheel away from the user = look up, and hwheel to
 * the right = look right. Thus scrolling moves the camera by -wheel, +hwheel.
 */
void applyRawWheel(ref MouseState p, in int wheel, in int hwheel,
    in int ctrlWheel, in bool touchpad
) {
    enum wheelDelta = 120;
    void zoomUnits(in int units, in int perNotch)
    {
        if (units == 0)
            return;
        if (p.wheelLeftover != 0 && (p.wheelLeftover > 0) != (units > 0))
            p.wheelLeftover = 0;
        p.wheelLeftover += units;
        immutable notchesUp = p.wheelLeftover / perNotch;
        p.wheelLeftover %= perNotch;
        if (notchesUp != 0) {
            p.wheelNotches -= notchesUp;
            p.whHist[notchesUp > 0 ? 1 : 2].wasTapped = true;
        }
    }
    if (! touchpad) {
        // Unchanged from before: Raw wheel: 120 per notch, any Ctrl.
        p.wheelLeftover += wheel + ctrlWheel;
        immutable notchesUp = p.wheelLeftover / wheelDelta;
        p.wheelLeftover %= wheelDelta;
        if (notchesUp != 0) {
            p.wheelNotches -= notchesUp;
            p.whHist[notchesUp > 0 ? 1 : 2].wasTapped = true;
        }
        return;
    }
    zoomUnits(ctrlWheel, 2 * wheelDelta);
    // One full notch of two-finger travel scrolls 60 screen pixels.
    enum pixelsPerNotch = 60;
    p.scrollLeftover += Point(hwheel, -wheel) * pixelsPerNotch;
    immutable Point px = Point(p.scrollLeftover.x / wheelDelta,
        p.scrollLeftover.y / wheelDelta);
    p.scrollLeftover -= px * wheelDelta;
    p.scrollWheel += px;
}

unittest {
    MouseState m;
    // A wheel mouse zooms by notches, Ctrl or not.
    applyRawWheel(m, 120, 0, 0, false);
    assert (m.wheelNotches == -1 && m.scrollWheel == Point(0, 0));
    applyRawWheel(m, 0, 0, -240, false);
    assert (m.wheelNotches == 1);

    // A touchpad scrolls with two fingers and never zooms that way.
    MouseState t;
    foreach (i; 0 .. 12) {
        applyRawWheel(t, 10, 0, 0, true); // 12 small steps = 1 notch
    }
    assert (t.wheelNotches == 0 && t.scrollWheel == Point(0, -60));
    applyRawWheel(t, 0, -30, 0, true);
    assert (t.scrollWheel == Point(-15, -60));

    // A touchpad's pinch zooms by 240 units, and pinching back undoes it.
    MouseState z;
    applyRawWheel(z, 0, 0, 200, true);
    assert (z.wheelNotches == 0);
    applyRawWheel(z, 0, 0, 40, true);
    assert (z.wheelNotches == -1); // zoom in once
    applyRawWheel(z, 0, 0, 100, true);
    applyRawWheel(z, 0, 0, -240, true); // the leftover 100 is dropped
    assert (z.wheelNotches == 0);
}

// Self-test only. Call after calc(). Like a touchpad of (player) that sends
// these raw wheel units, see applyRawWheel.
void injectSyntheticTouchpadWheel(in int player, in int wheel,
    in int hwheel, in int ctrlWheel)
in { assert (_synthetic); }
do {
    applyRawWheel(_players[player], wheel, hwheel, ctrlWheel, true);
}

// Self-test only. Call after calc(). Turn the player's wheel, > 0 is down.
void injectSyntheticWheel(in int player, in int notches)
in { assert (_synthetic); }
do { with (_players[player]) {
    wheelNotches += notches;
    if (notches != 0) {
        whHist[notches < 0 ? 1 : 2].wasTapped = true;
    }
}}

/*
 * Self-test only, multi-mouse mode. Call after calc(). A synthetic device
 * with this id (0 .. numSyntheticDevices) clicks. If no player has claimed
 * it, it appears in unclaimedDeviceClicks(). The claimed devices' players
 * get their input from injectSyntheticMouse() instead.
 */
enum numSyntheticDevices = 4;

void injectSyntheticDeviceClick(in int id)
in {
    assert (_synthetic);
    assert (id >= 0 && id < numSyntheticDevices);
}
do {
    rememberSyntheticDevice(id);
    if (! _multi || isAssigned(id)) {
        return;
    }
    _unclaimedClicks ~= id;
}

void initialize()
{
    // A5 must have been initialized already.
    al_install_mouse();
    assert (! _queue);
    _queue = al_create_event_queue();
    assert (_queue);
    al_register_event_source(_queue, al_get_mouse_event_source());

    if (theA5display) {
        al_hide_mouse_cursor(theA5display);
        foreach (int i; 0 .. _numPlayers) {
            MouseState* p = &_players[i];
            p.own = defaultPosition(i);
            p.freezeRevert = p.own;
            p.areaIsWholeDisplay = true;
        }
        _lastWarp = Point(xl / 2, yl / 2);
        if (_multi && ! _synthetic) {
            rawMouseInstall(theA5display);
        }
        if (_synthetic) {
            al_show_mouse_cursor(theA5display);
        }
        if (_mouseLog) {
            logf("Mouse log: display %dx%d, flags %x, %s", xl, yl,
                al_get_display_flags(theA5display),
                displayDiag(theA5display));
        }
    }
}

void deinitialize()
{
    if (_multi) {
        rawMouseRemove(); // Nop if the self-test didn't install it.
    }
    if (_queue) {
        al_unregister_event_source(_queue, al_get_mouse_event_source());
        al_destroy_event_queue(_queue);
        _queue = null;
        al_uninstall_mouse();
    }
}

void calc()
{
    _curIdx = 0;
    _unclaimedClicks = null;
    foreach (ref p; _players[0 .. _numPlayers]) {
        foreach (ref hist; p.mbHist) hist.resetTappedAndReleased;
        foreach (ref hist; p.whHist) hist.resetTappedAndReleased;
        p.mickey = p.mickeyLeftover;
        p.wheelNotches = 0;
        p.scrollWheel = Point(0, 0);
    }

    if (_synthetic) {
        drainAllegroMouseEvents();
    }
    else if (_multi) {
        drainAllegroMouseEvents();
        consumeRawMice();
    }
    else {
        consumeAllegroMouseEvents();
    }
    foreach (ref p; _players[0 .. _numPlayers]) {
        foreach (ref hist; p.mbHist) {
            hist.updateHeldAccordingToTapped();
        }
    }
    // Do nothing for whHist. You can't hold wheel-notch-counting hotkeys.

    if (_synthetic) {
        _trapMouse = true; // for edge scrolling, wherever the system cursor is
    }
    else if (_multi) {
        handleTrappedMiceInMultiMode();
    }

    foreach (ref p; _players[0 .. _numPlayers]) {
        p.freezeRevert = p.own; // make backup from previous calc()
        p.own += p.mickey / mouseStandardDivisor;
        p.mickeyLeftover = p.mickey % mouseStandardDivisor; // signed %

        immutable Rect r = p.areaIsWholeDisplay ? Rect(0, 0, xl, yl) : p.area;
        if (p.own.x < r.x) p.own.x = r.x;
        if (p.own.y < r.y) p.own.y = r.y;
        if (p.own.x >= r.x + r.xl) p.own.x = r.x + r.xl - 1;
        if (p.own.y >= r.y + r.yl) p.own.y = r.y + r.yl - 1;
    }
    if (! _multi && ! _synthetic) {
        // After moving the game pointer: The hidden system cursor follows it.
        handleTrappedMouse();
    }
    if (_multi && ! _synthetic) {
        logMultiMouseOncePerSecond();
    }
    if (_mouseLog) {
        logMouseTick();
    }
}

/*
 * Developer switch --mouse-log: Log every Allegro mouse event, every warp,
 * and, whenever something changed, the game pointer next to the system
 * cursor (both in window coordinates) to user/log.txt.
 */
void enableMouseLog() { _mouseLog = true; }

void freezeMouseX() { _cur.own.x = _cur.freezeRevert.x; _frozen = true; }
void freezeMouseY() { _cur.own.y = _cur.freezeRevert.y; _frozen = true; }

package:

// mbHist: 0 = unused, 1 = lmb, 2 = rmb, 3 = mmb, 4+ = extras
// whHist: 0 = unused, 1 = Wheel notch up, 2 = wheel notch down
@property ref KeyHistory[Key.firstInvalidMouseButton] _mbHist()
    nothrow @safe @nogc { return _cur.mbHist; }
@property ref KeyHistory[Key.firstInvalidWheelDirection] _whHist()
    nothrow @safe @nogc { return _cur.whHist; }

///////////////////////////////////////////////////////////////////////////////
private: ///////////////////////////////////////////////////////////// :private
///////////////////////////////////////////////////////////////////////////////

struct MouseState {
    Point own; // where is the cursor on the Lix screen
    Point freezeRevert; // previous main loop's own
    Point mickey; // Difference of own since last mainLoop
    Point mickeyLeftover; // leftover movement from the previous mickeys,
                          // yet unspent to own, for smoothening
    /*
     * Often 0. Only != 0 if we had mouse wheel activity in this main loop
     * iteration. If it's < 0, the wheel turned up. If > 0, it turned down.
     * This is inverted from how Allegro 5's mice events report the wheel axis.
     *
     * For fast wheel movement (scrolling through a list), you'll want to see
     * directly by how many notches (possibly more than a single one) we moved
     * this altick. It won't be enough to treat the wheel as a mere hotkey then.
     */
    int wheelNotches;

    KeyHistory[Key.firstInvalidMouseButton] mbHist;
    KeyHistory[Key.firstInvalidWheelDirection] whHist;

    Rect area; // clamp own into this unless areaIsWholeDisplay
    bool areaIsWholeDisplay = true;

    // Multi-mouse mode only
    int speedPercent = 100;
    int rawSlot = -1; // index into the raw device list, -1 = unassigned
    int wheelLeftover; // raw wheel units not yet worth a full notch
    Point scrollWheel; // touchpad scrolling this tick, screen pixels
    Point scrollLeftover; // raw units * scrollPixelsPerUnit not yet a pixel
    int secEvents, secDx, secDy, secClicks; // for the log
}

ALLEGRO_EVENT_QUEUE* _queue;

bool _trapMouse = true;

bool _multi = false;
bool _permanent = false; // multi-mouse since program start, --multimouse
bool _autoAssign = true; // multi only: next device to send input gets a player
bool _synthetic = false; // self-test, implies nothing about _multi
int _numPlayers = 1;
int _curIdx = 0;
MouseState[maxMousePlayers] _players;

ref MouseState _cur() nothrow @safe @nogc { return _players[_curIdx]; }

alias _dSpeed = basics.globals.ticksForDoubleClick;

int xl() { assert (theA5display); return al_get_display_width (theA5display); }
int yl() { assert (theA5display); return al_get_display_height(theA5display); }



void consumeAllegroMouseEvents()
{
    // I will adhere to my convention from C++/A4 Lix to multiply all incoming
    // mouse movements by the mouse speed, and then later divide by constant
    ALLEGRO_EVENT event;
    while (al_get_next_event(_queue, &event)) {
        if (event.mouse.display != theA5display)
            continue;
        if (_mouseLog) {
            logMouseEvent(event);
        }

        switch (event.type) {
        case ALLEGRO_EVENT_MOUSE_AXES:
            if (! _trapMouse) {
                // The system cursor is visible over our window, e.g., while
                // another window is active. Show our cursor at the same spot,
                // there, a click will trap the mouse.
                _cur.own = Point(event.mouse.x, event.mouse.y);
                _cur.mickey = Point(0, 0);
            }
            else if (! isBuggyJump(&event)) {
                _cur.mickey += Point(event.mouse.dx, event.mouse.dy)
                        * opt.mouseSpeed.value;
            }
            if (event.mouse.dz != 0) {
                _cur.wheelNotches -= event.mouse.dz;
                _whHist[event.mouse.dz > 0 ? 1 : 2].wasTapped = true;
            }
            break;

        case ALLEGRO_EVENT_MOUSE_BUTTON_DOWN:
            if (event.mouse.button < 0 || event.mouse.button >= _mbHist.length)
                break;
            _mbHist[event.mouse.button].wasTapped = true;
            _trapMouse = true;
            break;

        case ALLEGRO_EVENT_MOUSE_BUTTON_UP:
            if (event.mouse.button < 0 || event.mouse.button >= _mbHist.length)
                break;
            _mbHist[event.mouse.button].wasReleased = true;
            break;

        // This occurs after centralizing the mouse manually.
        case ALLEGRO_EVENT_MOUSE_WARPED:
            break;

        case ALLEGRO_EVENT_MOUSE_ENTER_DISPLAY:
            if (hardware.display.displayActive)
                _trapMouse = true;
            // Nepster 2016-06: When entering the display, the ingame
            // cursor should jump to where we entered.
            // This would sometimes trigger when the hardware mouse is close
            // to the window edge, and is reset by al_set_mouse_xy(), see
            // handleTrappedMouse(). To guard against this, we move the mouse
            // only if hardware x or y are sufficiently far away from where
            // we have warped the hardware mouse.
            if (   abs(event.mouse.x - _lastWarp.x) > 5
                || abs(event.mouse.y - _lastWarp.y) > 5) {
                _cur.own = Point(event.mouse.x, event.mouse.y);
                _cur.mickey = Point(0, 0);
            }
            break;

        case ALLEGRO_EVENT_MOUSE_LEAVE_DISPLAY:
            _trapMouse = false;
            // Hand over at the same spot: Our cursor waits at the edge where
            // the system cursor has left, not where our last event put it.
            int sx, sy;
            bool drawn;
            if (systemCursorInWindow(theA5display, sx, sy, drawn)) {
                _cur.own = Point(clamp(sx, 0, xl - 1), clamp(sy, 0, yl - 1));
                _cur.mickey = Point(0, 0);
            }
            break;

        default:
            break;
        }
    }
}

bool isBuggyJump(const ALLEGRO_EVENT* event)
in {
    assert (event.type == ALLEGRO_EVENT_MOUSE_AXES
        ||  event.type == ALLEGRO_EVENT_MOUSE_WARPED);
}
do {
    // I had massive jumps on hardware mouse warp on Arch 2017, Al 5.2.
    // So did Forestidia: https://www.lemmingsforums.net/index.php?topic=3487
    // Guard only against huge jumps over almost half the screen.
    return event.mouse.dx.abs > xl/3 || event.mouse.dy.abs > yl/3;
}

void handleTrappedMouse()
{
    immutable bool holdScrolling = _frozen;
    _frozen = false;
    if (! _trapMouse) {
        al_show_mouse_cursor(theA5display);
        return;
    }
    al_hide_mouse_cursor(theA5display);
    ALLEGRO_MOUSE_STATE state;
    al_get_mouse_state(&state);
    immutable sys = Point(al_get_mouse_state_axis(&state, 0),
                          al_get_mouse_state_axis(&state, 1));
    immutable center = Point(xl/2, yl/2);

    if (! opt.fastMovementFreesMouse.value) {
        // Hard to leave: Keep the hidden system cursor at the center.
        if (sys != center)
            warpSystemCursor(sys, center);
        return;
    }
    // Easy to leave. The hidden system cursor stays where our cursor is,
    // thus it leaves the window where our cursor touches the edge. We warp
    // it back only from the outer 16ths of the window, therefore a slow push
    // against the edge stays trapped for edge scrolling, and only a fast
    // movement leaves the window.
    bool isCloseToEdge(in int pos, in int length)
    {
        return pos * 16 < length || pos * 16 >= length * 15;
    }
    immutable bool nearEdge = isCloseToEdge(sys.x, xl)
        || isCloseToEdge(sys.y, yl);
    if (holdScrolling) {
        // Our cursor is frozen while the map scrolls; the movement is
        // unbounded. Keep the system cursor near the center, far from edges.
        if (nearEdge || abs(sys.x - center.x) > xl/4
                     || abs(sys.y - center.y) > yl/4)
            warpSystemCursor(sys, center);
        return;
    }
    immutable target = Point(
        clamp(_cur.own.x, (xl + 15) / 16, xl * 15 / 16 - 1),
        clamp(_cur.own.y, (yl + 15) / 16, yl * 15 / 16 - 1));
    // Tolerate tiny differences: Each warp races with the movement that
    // Windows hasn't yet sent to Allegro. With mouse speed 20, both cursors
    // move alike and we rarely warp at all.
    enum tolerance = 3;
    if (nearEdge || abs(sys.x - target.x) > tolerance
                 || abs(sys.y - target.y) > tolerance)
        warpSystemCursor(sys, target);
}

void warpSystemCursor(in Point from, in Point to)
{
    if (_mouseLog) {
        logf("Mouse log: warp system cursor %d/%d -> %d/%d, game pointer"
            ~ " %d/%d", from.x, from.y, to.x, to.y, _cur.own.x, _cur.own.y);
    }
    _lastWarp = to;
    al_set_mouse_xy(theA5display, to.x, to.y);
}

Point _lastWarp; // see the ENTER_DISPLAY event
bool _frozen; // freezeMouseX/Y since the previous calc(), i.e., hold-scrolling
bool _mouseLog = false;
Point _loggedOwn, _loggedSys;
bool _loggedTrap, _loggedDrawn;

void logMouseEvent(in ref ALLEGRO_EVENT event)
{
    immutable string name
        = event.type == ALLEGRO_EVENT_MOUSE_AXES ? "axes"
        : event.type == ALLEGRO_EVENT_MOUSE_BUTTON_DOWN ? "button down"
        : event.type == ALLEGRO_EVENT_MOUSE_BUTTON_UP ? "button up"
        : event.type == ALLEGRO_EVENT_MOUSE_WARPED ? "warped"
        : event.type == ALLEGRO_EVENT_MOUSE_ENTER_DISPLAY ? "ENTER"
        : event.type == ALLEGRO_EVENT_MOUSE_LEAVE_DISPLAY ? "LEAVE" : "other";
    immutable buggy = (event.type == ALLEGRO_EVENT_MOUSE_AXES
        || event.type == ALLEGRO_EVENT_MOUSE_WARPED) && isBuggyJump(&event);
    logf("Mouse log: event %s at %d/%d, d %d/%d%s", name,
        event.mouse.x, event.mouse.y, event.mouse.dx, event.mouse.dy,
        buggy ? ", DISCARDED as buggy jump" : "");
}

void logMouseTick()
{
    int sx, sy;
    bool drawn;
    systemCursorInWindow(theA5display, sx, sy, drawn);
    immutable sys = Point(sx, sy);
    if (sys == _loggedSys && _cur.own == _loggedOwn
        && _trapMouse == _loggedTrap && drawn == _loggedDrawn)
        return;
    _loggedSys = sys;
    _loggedOwn = _cur.own;
    _loggedTrap = _trapMouse;
    _loggedDrawn = drawn;
    immutable insideX = sx >= 0 && sx < xl;
    immutable insideY = sy >= 0 && sy < yl;
    logf("Mouse log: tick %d: game pointer %d/%d, system cursor %d/%d (%s,"
        ~ " %s), distance %d/%d, trapped %s, active %s", timerTicks,
        _cur.own.x, _cur.own.y, sx, sy,
        insideX && insideY ? "inside" : "OUTSIDE",
        drawn ? "VISIBLE" : "hidden",
        sx - _cur.own.x, sy - _cur.own.y,
        _trapMouse, hardware.display.displayActive);
}

///////////////////////////////////////////////////////////////////////////////
// Multi-mouse mode

RawMouseInput[maxRawMice] _raw;
int[] _unclaimedClicks; // reset every calc(), see unclaimedDeviceClicks()
RawMouseName[maxRawMice] _rawNames; // resolved on discovery
bool[maxRawMice] _rawKnown;
long _nextLogTick;
int _secondsLogged;

// Allegro's axes and buttons are the sum of all devices. Ignore them.
void drainAllegroMouseEvents()
{
    ALLEGRO_EVENT event;
    while (al_get_next_event(_queue, &event)) { }
}

void consumeRawMice()
{
    rawMouseTake(_raw);
    discoverAndAssignDevices();
    foreach (int slot, const ref r; _raw) {
        if (r.used && r.presses[0] > 0 && ! isAssigned(slot)) {
            _unclaimedClicks ~= slot;
        }
    }
    foreach (ref p; _players[0 .. _numPlayers]) {
        if (p.rawSlot < 0)
            continue;
        const RawMouseInput r = _raw[p.rawSlot];
        p.mickey += Point(r.dx, r.dy)
            * opt.mouseSpeed.value * p.speedPercent / 100;

        applyRawWheel(p, r.wheel, r.hwheel, r.ctrlWheel,
            _rawNames[p.rawSlot].nullHandle);
        if (_mouseLog && (r.wheel || r.hwheel || r.ctrlWheel)) {
            logf("Mouse log: tick %d: player %d, device %d (%s): wheel %d,"
                ~ " hwheel %d, ctrl-wheel %d -> %s, zoom notches %d,"
                ~ " scroll %d/%d px, leftover %d", timerTicks,
                &p - &_players[0] + 1, p.rawSlot, _rawNames[p.rawSlot].name,
                r.wheel, r.hwheel, r.ctrlWheel,
                _rawNames[p.rawSlot].nullHandle ? "touchpad" : "wheel mouse",
                p.wheelNotches, p.scrollWheel.x, p.scrollWheel.y,
                p.wheelLeftover);
        }
        // Counters, not states: Down and up within one tick is a click.
        // Raw button b is Allegro button b + 1. Ignore releases of presses
        // that we didn't see, e.g., of the click that claimed the device.
        foreach (b; 0 .. rawMouseButtons) {
            KeyHistory* h = &p.mbHist[b + 1];
            if (r.presses[b] > 0) h.wasTapped = true;
            if (r.releases[b] > 0 && (h.isHeldForAlticks > 0 || h.wasTapped))
                h.wasReleased = true;
        }
        p.secEvents += r.events;
        p.secDx += r.dx;
        p.secDy += r.dy;
        p.secClicks += r.presses[0] + r.presses[1];
    }
}

void discoverAndAssignDevices()
{
    foreach (int slot, const ref r; _raw) {
        if (! r.used || _rawKnown[slot])
            continue;
        _rawKnown[slot] = true;
        _rawNames[slot] = rawMouseName(r.handle);
        logf("Multimouse: device %d discovered: %s, handle %s, path %s",
            slot, _rawNames[slot].name, r.handle,
            _rawNames[slot].path == "" ? "none" : _rawNames[slot].path);
        // A reconnected device has a new handle, but the same path.
        foreach (i, ref p; _players[0 .. _numPlayers]) {
            if (p.rawSlot >= 0 && _rawNames[slot].path != ""
                && _rawNames[p.rawSlot].path == _rawNames[slot].path
            ) {
                logf("Multimouse: player %d reconnected, device %d -> %d",
                    i + 1, p.rawSlot, slot);
                p.rawSlot = slot;
                break;
            }
        }
    }
    // First device to send input becomes player 1, the next player 2, ...
    // A device that we only know from rawDeviceSlotByKey() has sent nothing.
    foreach (int slot, const ref r; _raw) {
        if (! _autoAssign)
            break;
        if (! r.used || r.events == 0 || isAssigned(slot))
            continue;
        foreach (i, ref p; _players[0 .. _numPlayers]) {
            if (p.rawSlot >= 0)
                continue;
            p.rawSlot = slot;
            logf("Multimouse: player %d <- device %d: %s",
                i + 1, slot, _rawNames[slot].name);
            break;
        }
    }
}

bool isAssigned(in int slot) nothrow @safe @nogc
{
    foreach (const ref p; _players[0 .. _numPlayers])
        if (p.rawSlot == slot)
            return true;
    return false;
}

/*
 * While we're the foreground window, the system cursor stays hidden and
 * confined to our client area, see rawMouseConfineSystemCursor. On focus
 * loss, we show and release it at once; hardware.rawmouse has already
 * released all held buttons then.
 */
void handleTrappedMiceInMultiMode()
{
    immutable fg = rawMouseWindowIsForeground();
    immutable wasConfined = rawMouseSystemCursorConfined();
    _trapMouse = fg;
    if (fg)
        al_hide_mouse_cursor(theA5display);
    else
        al_show_mouse_cursor(theA5display);
    rawMouseConfineSystemCursor(fg);
    if (wasConfined != rawMouseSystemCursorConfined())
        logf("Multimouse: system cursor %s", fg
            ? "hidden and confined to the window" : "shown and released");
}

void logMultiMouseOncePerSecond()
{
    if (timerTicks < _nextLogTick)
        return;
    _nextLogTick = timerTicks + ticksPerSecond;
    ++_secondsLogged;
    bool anyInput = false;
    foreach (const ref p; _players[0 .. _numPlayers])
        anyInput = anyInput || p.secEvents > 0;
    // After a few seconds, log only the seconds with input.
    if (anyInput || _secondsLogged <= 5) {
        foreach (i, ref p; _players[0 .. _numPlayers]) {
            logf("Multimouse: second %d, player %d, %s: events %d, raw %d/%d,"
                ~ " clicks %d, held %s, pos %d/%d, fg %s", _secondsLogged,
                i + 1, p.rawSlot < 0 ? "no device"
                    : _rawNames[p.rawSlot].name,
                p.secEvents, p.secDx, p.secDy, p.secClicks,
                p.mbHist[1].isHeldForAlticks > 0 ? "L" : "-",
                p.own.x, p.own.y, _trapMouse);
        }
    }
    foreach (ref p; _players[0 .. _numPlayers])
        p.secEvents = p.secDx = p.secDy = p.secClicks = 0;
}

Point defaultPosition(in int player)
{
    // In multi-mouse mode, spread the cursors to see them all.
    return Point(xl / 2 + player * xl / 8, yl / 2);
}

void resetButtonsAndMotion(ref MouseState p) nothrow @safe @nogc
{
    foreach (ref hist; p.mbHist) hist = KeyHistory.init;
    foreach (ref hist; p.whHist) hist = KeyHistory.init;
    p.mickey = Point(0, 0);
    p.mickeyLeftover = Point(0, 0);
    p.wheelNotches = 0;
    p.wheelLeftover = 0;
}

RawMouseName syntheticDeviceName(in int id)
{
    import std.format;
    RawMouseName ret;
    ret.path = format!"selftest-synthetic-device-%d"(id + 1);
    ret.vidPid = format!"5E1F:%04d"(id + 1);
    ret.product = format!"Synthetic mouse %d"(id + 1);
    ret.name = ret.vidPid ~ " " ~ ret.product;
    return ret;
}

void rememberSyntheticDevice(in int id)
{
    if (! _rawKnown[id]) {
        _rawKnown[id] = true;
        _rawNames[id] = syntheticDeviceName(id);
    }
}
