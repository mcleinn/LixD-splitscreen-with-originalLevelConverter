module mainloop.flowtest;

/*
 * Developer-only self-test of the local battle's menus, see
 * doc/cmdargs.txt, --splitscreen-selftest=flow. Lix starts as usual with
 * the single mouse. This script clicks through the main menu, the level
 * browser, the device-claim screen, and the outcome screen, twice. The
 * games in between are scripted in game.core.splittest, which also owns
 * the synthetic input and the screenshots. At the end, it opens the options
 * menu for screenshots of two tabs. If menu themes exist in local/themes/,
 * it chooses another theme and clicks OK, else it cancels. Then it checks
 * the theme in the main menu and exits.
 *
 * Synthetic devices 0, 1, 2 click on the claim screen. They never move the
 * real system cursor, and hardware.mouse never hides or confines it then.
 */

import std.algorithm;
import std.conv;
import std.format;
import std.range;

import basics.rect;
import file.filename;
import file.key.key;
import file.key.set;
import file.language;
import file.log;
import file.theme;
import opt = file.option.allopts;
import game.core.splittest;
import gui;
import mainloop.topscrn.base;
import mainloop.topscrn.localbat;
import mainloop.topscrn.other;
import menu.localbat.claim;
import menu.localbat.outcome;

static import hardware.mouse;
static import hardware.rawmouse; // to see that raw input is uninstalled

void flowSelfTestBeforeInput(TopLevelScreen screen)
{
    if (splitScreenSelfTestScenario == "carry" && screen !is null) {
        carrySelfTestBeforeInput(screen);
        return;
    }
    if (splitScreenSelfTestScenario != "flow" || screen is null) {
        return;
    }
    // Release last tick's keys even if their tap has changed the screen.
    foreach (k; _keysToRelease) {
        selfTestKey(k, false);
    }
    _keysToRelease = null;
    if (screen !is _screen) {
        _screen = screen;
        _t = 0;
        logf("Selftest: flow: screen %s at tick %d",
            typeid(cast(Object) screen).name, selfTestTick);
    }
    ++_t;
    if (auto s = cast(MainMenuScreen) screen) {
        if (_t == 1) {
            ++_menuVisits;
        }
        scriptMenu(s, _menuVisits);
    }
    else if (auto s = cast(BrowserLocalBattleScreen) screen) {
        if (_t == 1) {
            ++_browserVisits;
        }
        scriptBrowser(s, _browserVisits);
    }
    else if (auto s = cast(LocalBattleClaimScreen) screen) {
        if (_t == 1) {
            ++_claimVisits;
        }
        scriptClaim(s.claim, _claimVisits);
    }
    else if (auto s = cast(LocalBattleOutcomeScreen) screen) {
        if (_t == 1) {
            ++_outcomeVisits;
        }
        scriptOutcome(s.outcome, _outcomeVisits);
    }
    else if (auto s = cast(OptionsMenuScreen) screen) {
        scriptOptions(s);
    }
}

/*
 * --splitscreen-selftest=carry: Only the outcome screens are ours. After the
 * first game, check what the outcome screen offers and click Next level.
 * After the second game, log the screen and exit.
 */
void carrySelfTestBeforeInput(TopLevelScreen screen)
{
    if (screen !is _screen) {
        _screen = screen;
        _t = 0;
    }
    ++_t;
    auto s = cast(LocalBattleOutcomeScreen) screen;
    if (s is null) {
        return;
    }
    if (_t == 1) {
        ++_outcomeVisits;
    }
    if (_t == 3) {
        foreach (res; s.outcome.results) {
            say("carry outcome %d: rank %d, %s (%s), saved %s",
                _outcomeVisits, res.rank, res.name, res.style,
                res.saved.asText);
        }
        foreach (line; s.outcome.matchLines) {
            say("carry outcome %d: `%s'", _outcomeVisits, line);
        }
        say("carry outcome %d: games played %d, won %s", _outcomeVisits,
            s.match.gamesPlayed, s.match.gamesWon);
    }
    if (_outcomeVisits == 1) {
        if (_t == 4) {
            check(s.outcome.nextLevelButton.shown && s.nextLevel !is null,
                "carry outcome 1 offers the next level `%s'",
                s.nextLevel ? s.nextLevel.name : "none");
            selfTestScreenshot("carry-1-outcome");
        }
        click(0, s.outcome.nextLevelButton, 10);
    }
    else if (_t == 4) {
        selfTestScreenshot("carry-2-outcome");
    }
}

///////////////////////////////////////////////////////////////////////////////
private: //////////////////////////////////////////////////////////////////////
///////////////////////////////////////////////////////////////////////////////

TopLevelScreen _screen;
int _t; // main loop ticks since this screen appeared, 1 on the first
int _menuVisits, _browserVisits, _claimVisits, _outcomeVisits;
int _pass, _fail;
int[] _keysToRelease; // A5 key IDs to release on the next tick

enum string levelOk = "levels/network/2p/geoo/chasing.txt";
enum string levelOneTeam = "levels/network/2p/geoo/asymmetric/ivorytower.txt";

void check(Args...)(in bool ok, string fmt, Args args)
{
    ok ? ++_pass : ++_fail;
    logf("Selftest: CHECK %s: %s", format(fmt, args), ok ? "PASS" : "FAIL");
}

void say(Args...)(string fmt, Args args)
{
    logf("Selftest: flow: %s", format(fmt, args));
}

// Move (player)'s cursor onto (e) two ticks early, press at (at),
// release at (at + 1). Buttons in menus execute on release.
void click(in int player, in Element e, in int at)
{
    if (e is null) {
        return;
    }
    if (_t == at - 2) {
        selfTestMousePos(player, selfTestCenterOf(e));
    }
    if (_t == at) {
        selfTestMouseLeft(player, true);
    }
    if (_t == at + 1) {
        selfTestMouseLeft(player, false);
    }
}

void tapKey(in KeySet ks, in int at)
{
    if (ks.empty || ks[0].type != Key.Type.keyboardKey) {
        say("no keyboard key to tap for %s", ks);
        return;
    }
    if (_t == at) {
        selfTestKey(ks[0].keyboardKey, true);
        _keysToRelease ~= ks[0].keyboardKey;
    }
}

TextButton findButton(Element root, in string text)
{
    if (auto b = cast(TextButton) root) {
        if (b.text == text) {
            return b;
        }
    }
    foreach (ch; root.children) {
        if (auto found = findButton(ch, text)) {
            return found;
        }
    }
    return null;
}

void checkSingleMouseRestored(in string when)
{
    check(! hardware.mouse.multiMouse
        && hardware.mouse.numMousePlayers == 1
        && ! hardware.rawmouse.rawMouseInstalled
        && ! hardware.rawmouse.rawMouseSystemCursorConfined
        && hardware.mouse.mouseHeldLeft == 0
        && hardware.mouse.mousePlayerHasDevice(0),
        "%s: single mouse restored (multi %s, players %d, raw input %s,"
        ~ " confined %s, left held %d)", when, hardware.mouse.multiMouse,
        hardware.mouse.numMousePlayers,
        hardware.rawmouse.rawMouseInstalled,
        hardware.rawmouse.rawMouseSystemCursorConfined,
        hardware.mouse.mouseHeldLeft);
}

void scriptMenu(MainMenuScreen screen, in int visit)
{
    auto root = cast(Element) screen.elderForSelfTest;
    auto button = findButton(root, Lang.localBattleTitle.transl);
    if (_t == 3) {
        check(button !is null, "menu visit %d: main menu has `%s'", visit,
            Lang.localBattleTitle.transl);
        if (visit >= 2) {
            checkSingleMouseRestored(format!"menu visit %d"(visit));
        }
    }
    if (visit == 1 && _t == 5) {
        selfTestScreenshot("1-menu");
    }
    if (visit <= 2) {
        click(0, button, 10);
    }
    else if (visit == 3) {
        click(0, findButton(root, Lang.optionTitle.transl), 10);
    }
    else {
        if (_t == 3 && _themeAfterOptions !is null) {
            immutable string now = activeTheme ? activeTheme.name : "";
            check(now == _themeAfterOptions, "options switched the theme"
                ~ " without restart to `%s' (active: `%s')",
                _themeAfterOptions, now);
        }
        if (_t == 5) {
            if (_themeAfterOptions !is null) {
                selfTestScreenshot("10-menu-after-theme-switch");
            }
            say("summary of the menu checks: %d PASS, %d FAIL", _pass, _fail);
            selfTestExitSoon();
        }
    }
}

string _themeAfterOptions; // null if the options menu didn't switch

Label findLabel(Element root, in string text)
{
    if (auto l = cast(Label) root) {
        if (l.text == text) {
            return l;
        }
    }
    foreach (ch; root.children) {
        if (auto found = findLabel(ch, text)) {
            return found;
        }
    }
    return null;
}

// Screenshots of two tabs of the options menu, then cancel.
void scriptOptions(OptionsMenuScreen screen)
{
    auto root = cast(Element) screen.elderForSelfTest;
    click(0, findButton(root, Lang.optionGroupGeneral.transl), 4);
    if (_t == 9) {
        selfTestScreenshot("9a-options");
    }
    click(0, findButton(root, Lang.optionGroupGraphics.transl), 12);
    if (_t == 17) {
        selfTestScreenshot("9b-options-graphics");
    }
    // Switch between the built-in look and the first theme, if any.
    static Label themeLabel;
    if (_t == 18) {
        auto names = availableThemeNames();
        if (names.length) {
            _themeAfterOptions = chosenThemeName == "" ? names[0] : "";
            themeLabel = findLabel(root, _themeAfterOptions == ""
                ? Lang.optionMenuThemeBuiltIn.transl
                : themeTitle(_themeAfterOptions));
            say("options: choose theme `%s'", _themeAfterOptions);
        }
    }
    if (_themeAfterOptions is null) {
        click(0, findButton(root, Lang.commonCancel.transl), 20);
        return;
    }
    click(0, themeLabel, 22);
    click(0, findButton(root, Lang.commonOk.transl), 28);
}

void scriptBrowser(BrowserLocalBattleScreen screen, in int visit)
{
    auto brow = screen.browser;
    if (_t == 3) {
        checkSingleMouseRestored(format!"browser visit %d"(visit));
    }
    if (visit == 1 || visit == 3) {
        if (visit == 3 && _t == 3) {
            check(brow.fileRecent !is null
                && brow.fileRecent.rootless == levelOk,
                "browser remembers the last level: %s", brow.fileRecent
                ? brow.fileRecent.rootless : "none");
        }
        if (visit == 1 && _t == 5) {
            brow.highlight(new VfsFilename(levelOneTeam));
        }
        if (visit == 1) {
            tapKey(opt.keyMenuOkay.value, 8);
        }
        if (visit == 1 && _t == 14) {
            check(! screen.done && brow.levelRecent !is null
                && brow.levelRecent.intendedNumberOfPlayers < 2,
                "a level for %d player doesn't start",
                brow.levelRecent ? brow.levelRecent.intendedNumberOfPlayers
                : -1);
            selfTestScreenshot("2a-browser-1-team");
        }
        if (visit == 1 && _t == 18) {
            brow.highlight(new VfsFilename(levelOk));
        }
        if (visit == 1 && _t == 22) {
            selfTestScreenshot("2b-browser");
        }
        tapKey(opt.keyMenuOkay.value, visit == 1 ? 26 : 8);
    }
    else {
        tapKey(opt.keyMenuExit.value, 8);
    }
}

void scriptClaim(LocalBattleClaim claim, in int visit)
{
    void row(in int i, in string when)
    {
        say("%s: player %d: `%s', `%s', device %d, has device %s", when,
            i + 1, claim.row(i).deviceText, claim.row(i).speedText,
            hardware.mouse.mousePlayerDevice(i),
            hardware.mouse.mousePlayerHasDevice(i));
    }
    if (_t == 2) {
        say("claim visit %d: max players %d, pre-filled %d, prompt `%s'",
            visit, claim.maxPlayers, claim.numClaimed, claim.nextPromptText);
        foreach (int i; 0 .. claim.maxPlayers) {
            row(i, "on entry");
        }
        check(hardware.mouse.multiMouse
            && hardware.rawmouse.rawMouseInstalled
            && ! hardware.rawmouse.rawMouseSystemCursorConfined,
            "claim visit %d: multi-mouse on, raw input installed, system"
            ~ " cursor not confined (synthetic)", visit);
        check(claim.maxPlayers == 2,
            "claim screen allows %d players for a 2-team level",
            claim.maxPlayers);
    }
    if (_t == 4) {
        selfTestScreenshot(visit == 1 ? "3a-claim-entry"
            : "6-claim-prefilled");
    }
    if (visit >= 2) {
        if (_t == 3) {
            check(claim.numClaimed == 2
                && claim.row(0).deviceText.canFind("Synthetic mouse 1")
                && claim.row(1).deviceText.canFind("Synthetic mouse 2")
                && hardware.mouse.mousePlayerSpeedPercent(1) == 130,
                "claim visit %d is pre-filled with both devices and"
                ~ " player 2's speed 130 (%d)", visit,
                hardware.mouse.mousePlayerSpeedPercent(1));
        }
        click(0, claim.startButton, 10);
        return;
    }
    // Visit 1: Maybe pre-filled from an earlier run. Start over anyway.
    if (_t == 6 && claim.numClaimed > 0) {
        say("pre-filled from the user file, start over");
    }
    click(0, claim.startOverButton, 10);
    if (_t == 14) {
        check(claim.numClaimed == 0, "start over clears the claims");
    }
    if (_t == 16) hardware.mouse.injectSyntheticDeviceClick(0);
    if (_t == 17) {
        row(0, "after device 0 clicked");
        check(claim.numClaimed == 1
            && claim.row(0).deviceText.canFind("Synthetic mouse 1"),
            "first clicking device becomes player 1");
    }
    if (_t == 20) hardware.mouse.injectSyntheticDeviceClick(1);
    if (_t == 21) {
        check(claim.numClaimed == 2
            && claim.row(1).deviceText.canFind("Synthetic mouse 2"),
            "second clicking device becomes player 2");
        check(claim.readyPromptText != "" && claim.startButton.shown,
            "start offered with 2 players: `%s'", claim.readyPromptText);
    }
    if (_t == 24) {
        selfTestScreenshot("3b-claim-two");
    }
    click(0, claim.startOverButton, 30);
    if (_t == 33) {
        check(claim.numClaimed == 0 && ! claim.startButton.shown,
            "start over again clears both");
    }
    if (_t == 34) hardware.mouse.injectSyntheticDeviceClick(0);
    if (_t == 37) hardware.mouse.injectSyntheticDeviceClick(1);
    if (_t == 40) hardware.mouse.injectSyntheticDeviceClick(2);
    if (_t == 41) {
        check(claim.numClaimed == 2 && hardware.mouse.mousePlayerDevice(0)
            == 0 && hardware.mouse.mousePlayerDevice(1) == 1,
            "third device can't join a 2-team level");
    }
    // Player 2 turns the wheel up twice, then clicks its own "+".
    // A device that the user file knows starts with its remembered speed.
    static int speedBefore;
    if (_t == 44) {
        speedBefore = hardware.mouse.mousePlayerSpeedPercent(1);
        hardware.mouse.injectSyntheticWheel(1, -2);
    }
    click(1, claim.row(1).fasterButton, 48);
    if (_t == 52) {
        row(1, "after wheel and +");
        check(hardware.mouse.mousePlayerSpeedPercent(1) == speedBefore + 30,
            "player 2 sets own speed with wheel and own click on +"
            ~ " (%d -> %d)", speedBefore,
            hardware.mouse.mousePlayerSpeedPercent(1));
    }
    // Player 1 removes player 2, then player 2 comes back.
    click(0, claim.row(1).removeButton, 56);
    if (_t == 59) {
        check(claim.numClaimed == 1, "player 1 removes player 2");
    }
    if (_t == 60) hardware.mouse.injectSyntheticDeviceClick(1);
    if (_t == 61) {
        // Wheel to 130 %, the next visit expects that.
        speedBefore = hardware.mouse.mousePlayerSpeedPercent(1);
        hardware.mouse.injectSyntheticWheel(1, (speedBefore - 130) / 10);
    }
    if (_t == 63) {
        row(1, "after re-claim");
        check(claim.numClaimed == 2
            && hardware.mouse.mousePlayerSpeedPercent(1) == 130,
            "player 2 re-claims and sets speed 130");
        // For the screenshot: Player 1 on Start, player 2 on its row.
        selfTestMousePos(0, selfTestCenterOf(claim.startButton));
        selfTestMousePos(1, selfTestCenterOf(claim.row(1).slowerButton)
            + Point(-60, 0));
    }
    if (_t == 66) {
        selfTestScreenshot("3c-claim-ready");
    }
    click(0, claim.startButton, 72);
}

void scriptOutcome(LocalBattleOutcome outcome, in int visit)
{
    if (_t == 3) {
        foreach (res; outcome.results) {
            say("outcome visit %d: rank %d, %s (%s), saved %s", visit,
                res.rank, res.name, res.style, res.saved.asText);
        }
        immutable draw = outcome.results.length == 2
            && outcome.results.all!(r => r.rank == 1);
        // Both games end with 0 lix saved by both: Nuke or exit early.
        check(draw && outcome.headline == Lang.localBattleDraw.transl,
            "outcome visit %d shows a draw of 2 teams, headline `%s'",
            visit, outcome.headline);
        string[] names = outcome.results.map!(r => r.name.idup).array;
        check(names.sort.equal(
            [opt.userName != "" ? opt.userName
            : Lang.localBattlePlayer.translf(1),
            Lang.localBattlePlayer.translf(2)].sort),
            "outcome names the local players");
        check(hardware.mouse.multiMouse, "multi-mouse still on in outcome");
    }
    if (_t == 5 && visit <= 2) {
        selfTestScreenshot(visit == 1 ? "5-outcome" : "8-outcome-ended");
    }
    // 1: Play again (same players), 2: Esc to the browser, 3: click back.
    if (visit == 1) {
        click(0, outcome.playAgainButton, 10);
    }
    else if (visit == 2) {
        tapKey(opt.keyMenuExit.value, 10);
    }
    else {
        click(0, outcome.gotoBrowserButton, 10);
    }
}
