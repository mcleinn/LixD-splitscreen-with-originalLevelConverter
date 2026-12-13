module menu.localbat.claim;

/*
 * Before a local battle: Each player claims a pointing device by clicking
 * with it. Player 1 claims first, then player 2, ... Each player can set the
 * speed of the own cursor: Raw input is unaccelerated, and a touchpad needs
 * a different speed than a mouse.
 *
 * This switches hardware.mouse into multi-mouse mode. Whoever leaves the
 * local battle switches it off again, see mainloop.topscrn.localbat.
 *
 * Only player 1's cursor operates the GUI as usual. The rows of the other
 * players react to their own players' clicks, too, see clickedByAnyone().
 */

import std.algorithm;
import std.conv;
import std.format;
import std.range;

import file.language;
import file.log;
import opt = file.option.allopts;
import file.option.useropt : LocalBattleMouse;
import game.core.seat; // localBattleStyles, localBattlePlayerName
import graphic.internal;
import gui;
import hardware.mouse;
import level.level;

class LocalBattleClaim : Window {
private:
    immutable int _maxPlayers;
    ClaimRow[] _rows;
    Label _levelName;
    Label _nextPrompt;
    Label _readyPrompt;
    Label _limit;
    Label _speedHint;
    Label _carryRule; // empty unless the level has #CARRY_OVER_MAX
    TextButton _start;
    TextButton _startOver;
    TextButton _back;
    ExitWith _exitWith;

    float _cxl; // width of the centered content
    enum float rowsY = 110;
    enum float rowYlg = 30;
    enum speedStep = 10;

public:
    enum ExitWith {
        notYet,
        startGame,
        back,
    }

    this(in Level level)
    {
        _maxPlayers = maxPlayersFor(level);
        // Full screen as the other menus: Nothing of the browser remains.
        super(new Geom(0, 0, gui.screenXlg, gui.screenYlg),
            Lang.localBattleClaimTitle.transl);
        _cxl = min(xlg - 40f, 700f);
        immutable float rowsEnd = rowsY + _maxPlayers * rowYlg;
        immutable float y0 = max(Window.titleYlg,
            (ylg - rowsEnd - 90) / 2).to!int;
        _levelName = newDynamicLabel(y0 + 30);
        _levelName.text = level.name;
        _nextPrompt = newDynamicLabel(y0 + 50);
        _readyPrompt = newDynamicLabel(y0 + 70);
        foreach (int i; 0 .. _maxPlayers) {
            _rows ~= new ClaimRow(new Geom(0, y0 + rowsY + i * rowYlg,
                _cxl, rowYlg - 4, From.TOP), i);
        }
        _limit = newDynamicLabel(y0 + rowsEnd);
        _limit.text = Lang.localBattleClaimTeams.translf(_maxPlayers);
        _speedHint = newDynamicLabel(y0 + rowsEnd + 20);
        _speedHint.text = Lang.localBattleSpeedHint.transl;
        _carryRule = newDynamicLabel(y0 + rowsEnd + 40);
        _carryRule.text = level.carryOverMax <= 0 ? ""
            : Lang.localBattleCarryRule.translf(level.initial,
                level.carryOverMax);

        immutable float butXlg = (_cxl - 40) / 3;
        immutable float butY = y0 + rowsEnd + 60;
        _startOver = new TextButton(new Geom(-butXlg - 20, butY, butXlg, 30,
            From.TOP), Lang.localBattleStartOver.transl);
        _back = new TextButton(new Geom(0, butY, butXlg, 30, From.TOP),
            Lang.commonBack.transl);
        _back.hotkey = opt.keyMenuExit.value;
        _start = new TextButton(new Geom(butXlg + 20, butY, butXlg, 30,
            From.TOP), Lang.localBattleStart.transl);
        _start.hotkey = opt.keyMenuOkay.value;
        addChildren(_levelName, _nextPrompt, _readyPrompt, _limit,
            _speedHint, _carryRule, _startOver, _back, _start);
        foreach (row; _rows) {
            addChild(row);
        }

        hardware.mouse.startMultiMouse(_maxPlayers);
        prefillFromOptions();
        updateTexts();
    }

    /*
     * Side-by-side views narrower than minViewXlg would squeeze the
     * panel too much. We have only as many teams as the level has.
     */
    static int maxPlayersFor(in Level level)
    {
        enum float minViewXlg = 380;
        immutable int byScreen = max(2, (gui.screenXlg / minViewXlg).to!int);
        return min(hardware.mouse.maxMousePlayers,
            level.intendedNumberOfPlayers, byScreen);
    }

    ExitWith exitWith() const pure nothrow @safe @nogc { return _exitWith; }
    int maxPlayers() const pure nothrow @safe @nogc { return _maxPlayers; }

    int numClaimed() const nothrow @safe @nogc
    {
        int ret = 0;
        while (ret < _maxPlayers && mousePlayerHasDevice(ret)) {
            ++ret;
        }
        return ret;
    }

    // For the self-test: What the screen shows and where to click.
    const(ClaimRow) row(in int i) const { return _rows[i]; }
    const(TextButton) startButton() const { return _start; }
    const(TextButton) startOverButton() const { return _startOver; }
    const(TextButton) backButton() const { return _back; }
    string nextPromptText() const { return _nextPrompt.text; }
    string readyPromptText() const { return _readyPrompt.text; }

protected:
    override void calcSelf()
    {
        claimClickingDevices();
        calcEachPlayersOwnControls();
        if (_startOver.execute) {
            foreach_reverse (int i; 0 .. _maxPlayers) {
                unclaimDevice(i);
            }
            log("Local battle: claims cleared, start over");
        }
        else if (_back.execute) {
            _exitWith = ExitWith.back;
        }
        else if (_start.execute && numClaimed >= 2) {
            startGame();
        }
        updateTexts();
    }

private:
    Label newDynamicLabel(in float y)
    {
        auto ret = new Label(new Geom(0, y, _cxl, 20, From.TOP));
        ret.undrawBeforeDraw = true;
        return ret;
    }

    void prefillFromOptions()
    {
        if (numClaimed > 0) {
            return; // --multimouse has assigned devices already.
        }
        const remembered = opt.localBattleMice.mice[
            0 .. opt.localBattleMice.numClaimed];
        int next = 0;
        foreach (m; remembered) {
            if (next >= _maxPlayers) {
                break;
            }
            immutable slot = rawDeviceSlotByKey(m.deviceKey);
            if (slot < 0 || iota(next).any!(i => mousePlayerDevice(i) == slot)) {
                continue;
            }
            claimDevice(next, slot);
            setMousePlayerSpeedPercent(next, m.speedPercent);
            ++next;
        }
        logf("Local battle: claim screen for up to %d players, pre-filled"
            ~ " %d of %d remembered devices", _maxPlayers, next,
            remembered.length);
    }

    void claimClickingDevices()
    {
        foreach (slot; unclaimedDeviceClicks.dup) {
            immutable int pl = numClaimed;
            if (pl >= _maxPlayers) {
                break;
            }
            claimDevice(pl, slot);
            setMousePlayerSpeedPercent(pl, opt.localBattleMice
                .rememberedSpeedPercent(rawDeviceKey(slot), 100));
        }
    }

    void calcEachPlayersOwnControls()
    {
        scope (exit) selectMousePlayer(0);
        foreach (int i; 0 .. numClaimed) {
            selectMousePlayer(i);
            // Wheel up (negative notches) makes the own cursor faster.
            immutable notches = mouseWheelNotches;
            if (notches != 0) {
                changeSpeed(i, -notches * speedStep);
            }
        }
        foreach (i, row; _rows.enumerate!int) {
            if (! mousePlayerHasDevice(i)) {
                continue;
            }
            if (clickedByAnyone(row._slower)) {
                changeSpeed(i, -speedStep);
            }
            if (clickedByAnyone(row._faster)) {
                changeSpeed(i, speedStep);
            }
            if (clickedByAnyone(row._remove)) {
                removePlayer(i);
                break; // The rows have changed.
            }
        }
    }

    /*
     * Player 1 clicks via the GUI as usual. For the other players, we test
     * their own cursors: Then each player can fix the own speed even if
     * player 1's device isn't usable yet.
     */
    bool clickedByAnyone(in Button b)
    {
        if (b.execute) {
            return true;
        }
        scope (exit) selectMousePlayer(0);
        foreach (int i; 1 .. numMousePlayers) {
            if (! mousePlayerHasDevice(i)) {
                continue;
            }
            selectMousePlayer(i);
            if (b.isMouseHere && mouseClickLeft) {
                return true;
            }
        }
        return false;
    }

    void changeSpeed(in int player, in int delta)
    {
        setMousePlayerSpeedPercent(player,
            mousePlayerSpeedPercent(player) + delta);
        logf("Local battle: player %d speed %d %%", player + 1,
            mousePlayerSpeedPercent(player));
    }

    // Later players move up: The claimed players stay 1, 2, ... without gap.
    void removePlayer(in int player)
    {
        immutable int n = numClaimed;
        foreach (int i; player .. n - 1) {
            immutable speed = mousePlayerSpeedPercent(i + 1);
            claimDevice(i, mousePlayerDevice(i + 1)); // moves it from i + 1
            setMousePlayerSpeedPercent(i, speed);
        }
        unclaimDevice(n - 1);
    }

    void startGame()
    {
        LocalBattleMouse[] claimed;
        foreach (int i; 0 .. numClaimed) {
            immutable key = rawDeviceKey(mousePlayerDevice(i));
            if (key != "") {
                claimed ~= LocalBattleMouse(key,
                    mousePlayerSpeedPercent(i));
            }
        }
        opt.localBattleMice.rememberClaimed(claimed);
        logf("Local battle: start with %d players", numClaimed);
        setNumMousePlayers(numClaimed);
        _exitWith = ExitWith.startGame;
    }

    void updateTexts()
    {
        immutable int n = numClaimed;
        _nextPrompt.text = n < _maxPlayers
            ? Lang.localBattleClaimNext.translf(n + 1) : "";
        _readyPrompt.text = n >= 2 ? Lang.localBattleClaimReady.transl : "";
        _start.shown = n >= 2;
        foreach (i, row; _rows.enumerate!int) {
            row.showPlayer(i < n ? deviceDisplayName(mousePlayerDevice(i))
                : i == n ? Lang.localBattleWaiting.transl : "",
                i < n ? mousePlayerSpeedPercent(i) : 0);
        }
    }
}

string deviceDisplayName(in int slot)
{
    const info = rawDeviceInfo(slot);
    if (info.nullHandle) {
        return Lang.localBattleTouchpad.transl;
    }
    if (info.product != "") {
        return info.vidPid == "" ? info.product
            : format!"%s (%s)"(info.product, info.vidPid);
    }
    return format!"%s %s"(Lang.localBattleMouse.transl,
        info.vidPid == "" ? "?" : info.vidPid);
}

// One row of the claim screen: Name in the team color, device, speed.
class ClaimRow : Element {
private:
    Label _name;
    Label _device;
    Label _speed;
    TextButton _slower;
    TextButton _faster;
    TextButton _remove;

public:
    this(Geom g, in int player)
    {
        super(g);
        _name = new Label(new Geom(0, 0, 140, ylg, From.LEFT),
            localBattlePlayerName(player));
        _name.color = getAlcol3DforStyle(localBattleStyles[player]).textColor;
        _device = new Label(new Geom(140, 0, xlg - 140 - 300, ylg,
            From.LEFT));
        _device.undrawBeforeDraw = true;
        _speed = new Label(new Geom(175, 0, 120, ylg, From.RIGHT));
        _speed.undrawBeforeDraw = true;
        _slower = new TextButton(new Geom(140, 0, 30, ylg, From.RIGHT),
            "−");
        _faster = new TextButton(new Geom(105, 0, 30, ylg, From.RIGHT), "+");
        _remove = new TextButton(new Geom(0, 0, 100, ylg, From.RIGHT),
            Lang.localBattleRemove.transl);
        addChildren(_name, _device, _speed, _slower, _faster, _remove);
    }

    // (speed) 0 hides the controls, the player has no device yet.
    void showPlayer(in string device, in int speed)
    {
        _device.text = device;
        _speed.text = speed > 0 ? format!"%s %d %%"(
            Lang.localBattleSpeed.transl, speed) : "";
        foreach (b; [_slower, _faster, _remove]) {
            b.shown = speed > 0;
        }
    }

    const pure nothrow @safe @nogc {
        string deviceText() { return _device.text; }
        string speedText() { return _speed.text; }
        const(TextButton) slowerButton() { return _slower; }
        const(TextButton) fasterButton() { return _faster; }
        const(TextButton) removeButton() { return _remove; }
    }
}
