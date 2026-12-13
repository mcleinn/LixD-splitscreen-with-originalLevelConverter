module game.core.game;

/*
 * Game is the _visual_ gameplay screen of the program: The part of the program that has
 * a skill panel at the bottom, a level map above, and occasionally dialogs.
 *
 * You should only construct a Game in interactive mode.
 * To unittest or to verify replays, create a Nurse directly.
 *
 * Game contains a Nurse. Game also contains UI to affect the nurse.
 *
 * Nurse contains states of physics. One of these states is in a Model and
 * thereby can advance. Other states are in a PhysicsCache and the nurse
 * loads them as appropriate to recalculate during netgames or framestepping.
 */

public import basics.cmdargs; // Runmode;
public import game.core.view;

import core.time;
import std.algorithm : all, any, min;
import std.conv; // float to int in prepare nurse
import std.exception;
import std.format;
import std.range;

import enumap;
import optional;

import basics.alleg5;
import basics.globals;
import basics.help : len;
import file.filename;
import file.trophy;
import file.replay;
import opt = file.option.allopts;

import game.argscrea;
import game.core.assignee;
import game.core.calc;
import game.core.chatarea;
import game.core.draw;
import game.core.scrstart;
import game.core.seat;
import game.core.speed;
import game.core.splatrul;
import game.core.splittest;
import game.core.tooltip;
import game.effect;
import game.exitwin;
import game.nurse.interact;
import game.panel.base;
import game.tweaker.tweaker;

import graphic.camera.mapncam;
import gui;
import hardware.display; // fps for framestepping speed
static import hardware.mouse;
import hardware.music;
import hardware.sound;
import level.level;
import net.client.client;
import net.client.richcli;
import physics;

class Game : IRoot, NetClientObserver {
public:
    const(Level) level;

package:
    /*
     * Each Seat has a map and a panel, see game.core.seat. Usually, there
     * is one Seat. map() and pan() return those of the currently selected
     * Seat. Split screen selects each Seat in turn via forEachSeat().
     *
     * The map does not hold the referential level image, that's
     * in cs.land and cs.lookup. Instead, the map loads a piece
     * of that land, blits gadgets and lixes on it, and blits the
     * result to the screen. It is both a renderer and a camera.
     */
    Seat[] _seats;
    int _seatNr;

    InteractiveNurse nurse;
    EffectManager _effect; // never null, never the NullEffectSink
    RichClient _netClient; // null unless playing/observing multiplayer

    long altickLastPhyu;

    // When we have time-shifted away from the server, we set this variable,
    // and let the physics update function gradually pay back this dept.
    // Is > 0 if we have to speed up, is < 0 if we have to slow down.
    // Should always be zero in singleplayer.
    long _alticksToAdjust;

    // Assignments for the next update go in here, and are only written into
    // the replay right before the update happens. If the replay is cut off
    // by skill assignment, the undispatched data is not cut off with it.
    // If the replay is cut off by explicit cutting (LMB into empty space),
    // the undispatched data too is emptied.
    Ply[] undispatchedAssignments;

    ReallyExitWindow modalWindow;
    TooltipLine _panelExplainer;
    TooltipLine _mapClickExplainer;
    Tweaker _tweaker; // Never null, but often hidden
    ChatArea _chatArea;
    SplatRuler _splatRuler;
    bool _replayWasRecentlyLoadedFromDisk;
    bool _gotoMainMenu;

private:
    Phyu _setLastPhyuToNowLastCalled = Phyu(-1);
    bool _wantSplitScreen; // decided before the replay exists, see view()
    int[Style] _startLix; // local battle carry-over, see ArgsToCreateGame

public:
    enum ticksNormalSpeed = ticksPerSecond / phyusPerSecondAtNormalSpeed;
    enum updatesAheadMany = ticksPerSecond / ticksNormalSpeed * 10;

    this(ArgsToCreateGame args)
    in {
        assert (args.level !is null);
        assert (args.level.playable,
            "Level is not playable. Don't create a Game for this.");
        assert (args.levelFilename !is null);
    }
    do {
        level = args.level;
        _startLix = args.startLix.dup;
        _replayWasRecentlyLoadedFromDisk = ! args.loadedReplay.empty;
        // Watching a loaded replay stays solotestBattle: Nobody can play.
        _wantSplitScreen = args.loadedReplay.empty
            && level.intendedNumberOfPlayers >= 2
            && hardware.mouse.multiMouse
            && hardware.mouse.numMousePlayers >= 2;
        if (args.loadedReplay.empty) {
            commonConstructor(generateFreshReplay(some(args.levelFilename)));
        }
        else {
            commonConstructor(args.loadedReplay.front.clone());
        }
    }

    this(RichClient client)
    {
        enforce(client, "Game started without networking client.");
        enforce(client.level, "Networking game started without level.");
        enforce(client.level.playable, "Networking level is unplayable.");

        level = client.level;
        _netClient = client;
        _netClient.register(this);
        _replayWasRecentlyLoadedFromDisk = false;
        commonConstructor(generateFreshReplay(no!Filename));
    }

    void dispose()
    {
        void rmElderAndNull(T)(ref T anElder)
        {
            if (anElder is null) {
                return;
            }
            gui.rmElder(anElder);
            anElder = null;
        }
        if (nurse && isSplitScreen) {
            foreach (seat; _seats) {
                hardware.mouse.setMousePlayerAreaToWholeDisplay(
                    seat.mousePlayer);
            }
            hardware.mouse.selectMousePlayer(0);
        }
        foreach (seat; _seats) {
            rmElderAndNull(seat.pan);
            rmElderAndNull(seat.chat);
            if (seat.map) {
                seat.map.dispose();
                seat.map = null;
            }
        }
        rmElderAndNull(_panelExplainer);
        rmElderAndNull(_mapClickExplainer);
        rmElderAndNull(_tweaker);
        rmElderAndNull(_chatArea);
        if (modalWindow) {
            gui.rmFocus(modalWindow);
            modalWindow = null;
        }
        if (nurse) {
            nurse.dispose();
            nurse = null;
        }
    }

    bool gotoMainMenu() const pure nothrow @safe @nogc { return _gotoMainMenu;}

    HalfTrophy halfTrophyOfLocalTribe() const
    {
        return nurse.trophyForTribe(localStyle);
    }

    const(Replay) replay() const { return nurse.constReplay; }

    // For the outcome of a local battle: Each tribe's score, unsorted.
    Score[] scoresOfAllTribes() const
    {
        return nurse.scores.array;
    }

    auto loseOwnershipOfRichClient()
    {
        if (! _netClient)
            return null;
        auto ret = _netClient;
        _netClient = null;

        if (_chatArea)
            _chatArea.saveUnsentMessageAndDispose();
        ret.unregister(this);
        return ret;
    }

    string filenamePrefixForScreenshot() const
    out (ret) { assert (ret != ""); }
    do {
        assert (nurse);
        assert (nurse.constReplay);
        foreach (fn; nurse.constReplay.levelFilename)
            if (fn.fileNoExtNoPre != "")
                return fn.fileNoExtNoPre;
        return cs.isBattle ? "battle" : "puzzle";
    }

    void work()
    {
        splitScreenSelfTestBeforeGameCalc(this); // nop unless developer test
        implGameCalc(this);
        splitScreenSelfTestAfterGameCalc(this);
    }
    void calc() { /* Empty, really a hack, we decide in work() */ }

    // We always draw ourselves.
    void reqDraw() { }
    bool draw() {
        implGameDraw(this);
        return true; // We've always drawn land/lix, even when window-covered.
    }

package:
    static int updatesBackMany()
    {
        // This is (1/lag) * 1 second. No lag => displayFPS == ticksPerSecond.
        return (ticksPerSecond + 1) * ticksPerSecond
            /  (displayFps     + 1) / ticksNormalSpeed;
    }

    inout(Seat) seat() inout pure nothrow @safe @nogc
    {
        return _seats[_seatNr];
    }

    inout(MapAndCamera) map() inout pure nothrow @safe @nogc
    {
        return _seats.length ? seat.map : null;
    }

    inout(Panel) pan() inout pure nothrow @safe @nogc
    {
        return _seats.length ? seat.pan : null;
    }

    bool isSplitScreen() const pure nothrow @safe @nogc
    {
        return view.isSplitScreen;
    }

    /*
     * Run (dg) once for each Seat with that Seat selected: map, pan,
     * localStyle, and in split screen also the mouse player. Afterwards,
     * select again what was selected before.
     */
    void forEachSeat(scope void delegate() dg)
    {
        immutable oldSeatNr = _seatNr;
        immutable oldMousePlayer = hardware.mouse.currentMousePlayer;
        scope (exit) {
            selectSeat(oldSeatNr);
            hardware.mouse.selectMousePlayer(oldMousePlayer);
        }
        foreach (int i; 0 .. _seats.len) {
            selectSeat(i);
            dg();
        }
    }

    bool isMouseOnLand() const nothrow @safe @nogc
    {
        assert (pan);
        assert (_tweaker, "even if hidden, this should be non-null");
        return ! pan.isMouseHere && ! _tweaker.isMouseHere;
    }

    // An "Aircut" is the act of clicking air to cancel the replay,
    // i.e., to remove all future assignments by clicking air.
    bool wouldWeAircutIfOptionAllowed() const
    {
        return view.canInterruptReplays
            && ! _replayWasRecentlyLoadedFromDisk
            && nurse.hasFuturePlies
            && isMouseOnLand;
    }

    // See wouldWeAircutOptionAllows. This finally heeds the options.
    bool willWeAircut() const
    {
        return wouldWeAircutIfOptionAllowed
            && (_tweaker.shown
                ? opt.airClicksCutWhenTweakerShown.value
                : opt.airClicksCutWhenTweakerHidden.value);
    }

    bool isInsertMode() const
    {
        return _tweaker.shown
            ? opt.insertAssignmentsWhenTweakerShown.value
            : opt.insertAssignmentsWhenTweakerHidden.value;
    }

    bool canAssignTo(in Assignee foundLix) const
    {
        return view.canAssignSkills
            && pan.chosenSkill != Ac.nothing
            && foundLix.facingOkay
            && foundLix.prio.isAssignable
            && ! localTribe.hasNuked;
    }

    auto cs() const pure nothrow @safe @nogc
    {
        return nurse.stateForUI;
    }

    Style localStyle() const pure nothrow @safe @nogc
    in { assert (_effect, "create effect manager before querying style"); }
    do { return _effect.localStyle; }

    const(Tribe) localTribe() const
    {
        return cs.tribes[localStyle];
    }

    View view() const pure nothrow @safe @nogc
    {
        assert (nurse && nurse.constReplay, "call view() after replay init");
        return createView(nurse.constReplay.numPlayers, _netClient,
            _wantSplitScreen);
    }

    void setLastPhyuToNow()
    {
        assert (this.nurse);
        if (_effect) {
            _effect.deleteAfter(nurse.now);
        }
        forEachSeat(() {
            if (! pan) {
                return;
            }
            pan.show(nurse.now, localTribe, level.ploder,
                cs.isOvertimeRunning, cs.overtimeRemainingInPhyus);
            if (cs.nukeNeedsAll) {
                pan.nukeOthersVoted = ! localTribe.hasVotedForNuke
                    && cs.tribes.playerTribes.any!(tr => tr.hasVotedForNuke);
            }
            foreach (sc; nurse.scores) {
                pan.update(sc);
            }
        });
        if (nurse.updatesSinceZero == 0 && _setLastPhyuToNowLastCalled != 0) {
            hardware.sound.playLoud(Sound.LETS_GO);
        }
        nurse.considerGC();
        _setLastPhyuToNowLastCalled = nurse.updatesSinceZero;
        altickLastPhyu = timerTicks;
    }

    bool singleplayerHasNuked() const
    {
        return cs.isPuzzle && cs.tribes.theSingleTribe.hasNuked;
    }

private:
    void commonConstructor(Replay rp)
    {
        _effect = new EffectManager(determineLocalStyle(rp));
        nurse = new InteractiveNurse(level, rp, _effect);
        // After the nurse has been created here, this.view() works.

        initializeSeats();
        initializePanel();
        initializeMapAndRepEdit();
        initializeConsole();
        stopMusic();
        _splatRuler = createSplatRuler();
        setLastPhyuToNow();
    }

    // playtestStyles: See game.core.seat, the local battle needs them, too.

    Replay generateFreshReplay(Optional!Filename levelFilename)
    {
        auto rp = levelFilename.match!(
            () => Replay.newNoLevelFilename(level.built),
            (fn) => Replay.newForLevel(fn, level.built));
        if (! _netClient) {
            // Either playing singleplayer or playtesting multiplayer alone.
            immutable numPl = level.intendedNumberOfPlayers.toPlNr;
            rp.permu = Permu(iota(PlNr(0), numPl).array);
            for (PlNr i = PlNr(0); i < numPl; ++i) {
                Profile p;
                // Split screen: Tell the local players apart on the board.
                p.name = _wantSplitScreen
                    ? localBattlePlayerName(i) : opt.userName;
                p.style = numPl <= 1 ? Style.garden
                    : _wantSplitScreen && i < localBattleStyles.len
                    ? localBattleStyles[i]
                    : i < playtestStyles.len ? playtestStyles[i] : Style.garden;
                if (auto wanted = p.style in _startLix) {
                    p.handicap.initialLix
                        = initialLixHandicap(level.initial, *wanted);
                }
                rp.addPlayer(PlNr(i), p);
            }
        }
        else {
            rp.permu = _netClient.permu;
            foreach (plNr, prof; _netClient.profilesInOurRoom)
                if (prof.feeling != Profile.Feeling.observing)
                    rp.addPlayer(plNr, prof);
        }
        return rp;
    }

    Style determineLocalStyle(in Replay rp) const
    in { assert (rp); }
    do {
        if (rp.players.length == 0)
            return Style.garden;
        if (_netClient) {
            auto ptr = _netClient.ourPlNr in rp.players;
            if (ptr)
                return ptr.style;
        }
        foreach (plNr, pl; rp.players)
            if (pl.name == opt.userName)
                return pl.style;
        // We aren't in the players list, but it's nonempty. Observe randomly.
        import std.random;
        return rp.players.byValue
            .drop(uniform(0, rp.players.length.to!int)).front.style;
    }

    void initializeSeats()
    in {
        assert (nurse);
        assert (_seats.length == 0);
    }
    do {
        if (! isSplitScreen) {
            _seats = [ new Seat ];
            _seats[0].style = localStyle;
            _seats[0].viewport = Rect(0, 0,
                gui.screenXls.to!int, gui.screenYls.to!int);
            return;
        }
        // Seat i controls PlNr(i) from generateFreshReplay. Further teams
        // have nobody to control them. Further mouse players are idle.
        immutable numSeats = min(hardware.mouse.numMousePlayers,
            nurse.constReplay.numPlayers);
        foreach (i, vp; splitScreenViewports(numSeats,
            gui.screenXls.to!int, gui.screenYls.to!int).enumerate!int
        ) {
            auto seat = new Seat;
            seat.mousePlayer = i;
            seat.style = nurse.constReplay.players[i.toPlNr].style;
            seat.viewport = vp;
            _seats ~= seat;
            _effect.treatAsLocalToo(seat.style);
            hardware.mouse.setMousePlayerArea(i, vp);
        }
        selectSeat(0);
    }

    void selectSeat(in int nr)
    {
        _seatNr = nr;
        if (isSplitScreen) {
            _effect.localStyle = seat.style;
            hardware.mouse.selectMousePlayer(seat.mousePlayer);
        }
    }

    void initializePanel()
    in {
        assert (nurse);
        assert (nurse.constReplay);
        assert (level);
        assert (_seats.all!(s => s.pan is null));
        assert (_panelExplainer is null);
        assert (_mapClickExplainer is null);
        assert (_tweaker is null);
    }
    do {
        forEachSeat(() {
            seat.pan = ! isSplitScreen ? new Panel(view, level.required)
                : new Panel(view, level.required, new Geom(
                    seat.viewport.x / gui.stretchFactor, 0,
                    seat.viewport.xl / gui.stretchFactor, panelYlg,
                    From.BOTTOM_LEFT));
            foreach (player; nurse.constReplay.players) {
                pan.add(player.style, player.name);
            }
            // Split screen: The GUI root can't calc the panels, it knows
            // only one mouse player at a time. game.core.calc calcs them.
            if (isSplitScreen) {
                gui.addDrawingOnlyElder(pan);
            }
            else {
                gui.addElder(pan);
            }
        });
        setLastPhyuToNow(); // to fill skills, needed for highlightFirstSkill
        forEachSeat(() { pan.chooseLeftmostSkill(); });

        _panelExplainer = new TooltipLine(new Geom(0, panelYlg,
            screenXlg - Tweaker.suggestedTweakerXlg, 20, From.BOTTOM_RIGHT));
        _mapClickExplainer = new TooltipLine(new Geom(0, 0,
            screenXlg - Tweaker.suggestedTweakerXlg, 20, From.TOP_RIGHT));

        // Workaround for github #473: Tooltips and the big score board
        // don't get along. For now, hide tooltips in modes with the board.
        immutable bool github473
            = opt.ingameTooltips.value && ! view.showScoreGraph;
        _panelExplainer.shown = github473;
        _mapClickExplainer.shown = github473;
        gui.addElder(_panelExplainer);
        gui.addElder(_mapClickExplainer);

        _tweaker = new Tweaker(new Geom(0, 0, Tweaker.suggestedTweakerXlg,
            screenYlg - panelYlg, From.TOP_RIGHT));
        _tweaker.hide();
        gui.addElder(_tweaker);
    }

    void initializeMapAndRepEdit()
    in {
        assert (_seats.all!(s => s.map is null));
    }
    do {
        forEachSeat(() {
            immutable mapXls = seat.viewport.xl;
            immutable mapYls = (gui.screenYls - gui.panelYls).to!int;
            immutable tweXls = (Tweaker.suggestedTweakerXlg
                * gui.context.stretchFactor).to!int;
            seat.map = new MapAndCamera(cs.land, enumap.enumap(
                MapAndCamera.CamSize.fullWidth, Point(mapXls, mapYls),
                MapAndCamera.CamSize.withTweaker,
                Point(mapXls - tweXls, mapYls)));
            if (isSplitScreen) {
                map.placeOnScreen(seat.viewport.topLeft);
            }
            this.centerCameraOnHatchAverage();
        });
    }

    void initializeConsole()
    {
        assert (! _chatArea);
        if (isSplitScreen) {
            // One console atop each player's map: Announcements like the
            // overtime must reach every player. Nobody can chat, there is
            // no network. _chatArea is the first seat's for code that
            // expects one console.
            foreach (seat; _seats) {
                seat.chat = new ChatArea(new Geom(
                    seat.viewport.x / gui.stretchFactor, 0,
                    seat.viewport.xl / gui.stretchFactor, 0), null);
                gui.addElder(seat.chat);
            }
            _chatArea = _seats[0].chat;
            return;
        }
        _chatArea = new ChatArea(new Geom(0, 0, gui.screenXlg, 0),
            _netClient);
        gui.addElder(_chatArea);
    }

public: // Implementation of NetClientObserver
    void onConnectionLost()
    {
        // Maybe too drastic? Lobby will catch us.
        this._gotoMainMenu = true;
    };

    void onPeerSendsPly(in Ply peersIncomingPly)
    {
        this.undispatchedAssignments ~= peersIncomingPly;
    };

    // The server tells us how many milliseconds have passed.
    // The client adds his networking lag to that value, then calls the
    // observer with the thereby-increased value of milliseconds.
    // Thus, here in GameCallbacks, (millis) is already the added value.
    void onMillisecondsSinceGameStart(in int millis) {
        this.recordServersWishSinceGameStart(dur!"msecs"(millis));
    }

    void onConnect() {}
    void onCannotConnect() {}
    void onVersionMisfit(in Version serverVersion) {}
    void onChatMessage(in Profile2022, in string chat) {}
    void onPeerDisconnect(in string peerName) {}
    void onPeerJoinsRoom(in Profile2022) {}
    void onPeerLeavesRoomTo(in string peerName, in Room toRoom) {}
    void onPeerChangesProfile(in Profile2022 old, in Profile2022 theNew) {}
    void onWeChangeRoom(in Room toRoom) {}
    void onListOfExistingRooms(in RoomListEntry2022[]) {}
    void onLevelSelect(in string peerNameOfChooser, in ubyte[] data) {}
    void onGameStart(in Permu) {}
}
