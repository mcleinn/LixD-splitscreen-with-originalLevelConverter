module menu.mainmenu;

/* This is shown after the game has started in graphical mode, before input.
 * When the game is run for the first time, the small dialogues asking
 * for language and name are shown first instead, and only then this.
 */

import std.algorithm : max;

import basics.arch;
import basics.globals;
import basics.alleg5 : allegroDllVersion;
import opt = file.option.allopts;
import file.language;
import gui;
import menu.menubg;
import net.versioning;

static import gui.theme;

static import basics.globals;
static import hardware.mouse; // Local battle needs several mice.
static import hardware.sound; // ...to warn about errors initializing audio.
                              // Maybe redesign into displaying the logfile?

class MainMenu : MenuWithBackground {
private:
    TextButton _single;
    TextButton _network;
    TextButton _localBattle; // null on platforms without several mice
    TextButton _replays;
    TextButton _options;
    TextButton _exit;

    enum butXlg = 200f; // large button length
    enum butSlg =  90f; // small button length
    enum butYlg =  40f; // any button's y length
    enum butSpg =  20f; // spacing

    // With a theme logo: logo on top, buttons as signs in rows of three
    enum signXlg = 170f;
    enum signYlg =  50f;
    float _logoYlg = 0; // 0 if we draw no logo

public:
    @property const pure nothrow @safe @nogc {
        bool gotoSingle()  { return _single .execute; }
        bool gotoNetwork() { return _network.execute; }
        bool gotoLocalBattle() { return _localBattle && _localBattle.execute; }
        bool gotoReplays() { return _replays.execute; }
        bool gotoOptions() { return _options.execute; }
        bool exitProgram() { return _exit  .execute; }
    }

    this()
    {
        enum ylBelowBottomButton = 100;
        if (gui.theme.logo !is null) {
            // The logo replaces the window and its title.
            super(new Geom(0, 0, gui.screenXlg, gui.screenYlg,
                Geom.From.CENTER), "");
            addSigns();
        }
        else {
            super(new Geom(0, 0,
                butXlg     + butSpg * 2,
                butYlg * numRows + butSpg * numRows
                    + Window.titleYlg + ylBelowBottomButton,
                Geom.From.CENTER),
                basics.globals.nameOfTheGame);
            addButtons();
        }
        addVersioning();
        warnAboutMissingMusic();
    }

protected:
    override void drawWindowOrThemeLogo()
    {
        if (_logoYlg <= 0) {
            super.drawWindowOrThemeLogo();
            return;
        }
        import basics.alleg5;
        import std.math : round;
        auto logo = gui.theme.logo;
        immutable int s = logoScale;
        immutable int xl = al_get_bitmap_width(logo) * s;
        immutable int yl = al_get_bitmap_height(logo) * s;
        al_draw_scaled_bitmap(logo, 0, 0, xl / s, yl / s,
            round(xs + (xls - xl) / 2f), round(ys + _logoTopYg * stretchFactor),
            xl, yl, 0);
    }

private:
    static int numRows() pure nothrow @safe @nogc
    {
        return hardware.mouse.multiMouseAvailable ? 5 : 4;
    }

    void addButtons()
    {
        TextButton buttextHeight(Geom.From from, in float height)
        {
            float heightg = Window.titleYlg + butSpg + height*(butYlg+butSpg);
            immutable bool half = from != Geom.From.TOP;
            return new TextButton(new Geom(
                half ? butSpg : 0,        heightg,
                half ? butSlg : butXlg,   butYlg, from));
        }
        // The local battle gets its own row below the network game.
        immutable int below = numRows - 4;
        _single  = buttextHeight(Geom.From.TOP,       0);
        _network = buttextHeight(Geom.From.TOP,       1);
        _replays = buttextHeight(Geom.From.TOP_LEFT , 2 + below);
        _options = buttextHeight(Geom.From.TOP_RIGHT, 2 + below);
        _exit    = buttextHeight(Geom.From.TOP,       3 + below);
        if (hardware.mouse.multiMouseAvailable) {
            _localBattle = buttextHeight(Geom.From.TOP, 2);
            _localBattle.text = Lang.localBattleTitle.transl;
            addChild(_localBattle);
        }
        _single .text = Lang.browserSingleTitle.transl;
        _network.text = Lang.winLobbyTitle.transl;
        _replays.text = Lang.browserReplayTitle.transl;
        _options.text = Lang.optionTitle.transl;
        _exit   .text = Lang.commonExit.transl;
        _single .hotkey = opt.keyMenuMainSingle.value;
        _network.hotkey = opt.keyMenuMainNetwork.value;
        _replays.hotkey = opt.keyMenuMainReplays.value;
        _options.hotkey = opt.keyMenuMainOptions.value;
        _exit   .hotkey = opt.keyMenuExit.value;
        addChildren(_single, _network, _replays, _options, _exit);
    }

    enum logoTopYg = 16f;
    enum ylBelowSigns = 80f; // room for the version labels
    float _logoTopYg = logoTopYg;

    int logoScale()
    {
        return gui.theme.logoScale(screenXls - 4 * thicks, screenYls * 0.3f);
    }

    // Like addButtons, but buttons are signs in rows of three below a logo.
    void addSigns()
    {
        import basics.alleg5 : al_get_bitmap_width, al_get_bitmap_height;
        _logoYlg = al_get_bitmap_height(gui.theme.logo) * logoScale
            / stretchFactor;
        // Without a theme sign image: plain buttons of signXlg * signYlg.
        float butXl = signXlg, butYl = signYlg; // the button, in geoms
        float aboveYl = 0, belowYl = 0, besideXl = 0; // the sign around it
        int scale = 1;
        auto board = gui.theme.signBoard;
        if (auto img = gui.theme.sign) {
            scale = signScale(board.xl, al_get_bitmap_width(img));
            immutable float f = scale / stretchFactor;
            butXl = board.xl * f;
            butYl = board.yl * f;
            aboveYl = board.y * f;
            belowYl = (al_get_bitmap_height(img) - board.y - board.yl) * f;
            besideXl = (al_get_bitmap_width(img) - board.xl) * f;
        }
        TextButton newSign()
        {
            return new SignButton(new Geom(0, 0, butXl, butYl), scale);
        }
        _single  = newSign();
        _network = newSign();
        _replays = newSign();
        _options = newSign();
        _exit    = newSign();
        TextButton[] signs = [_single, _network];
        if (hardware.mouse.multiMouseAvailable) {
            _localBattle = newSign();
            _localBattle.text = Lang.localBattleTitle.transl;
            signs ~= _localBattle;
        }
        signs ~= [_replays, _options, _exit];
        // Logo and rows of signs as one block, centered above the versions.
        enum gapBelowLogo = 24f;
        enum rowGap = 12f;
        immutable int rows = (cast (int) signs.length + 2) / 3;
        immutable float rowYl = aboveYl + butYl + belowYl;
        immutable float cellXl = butXl + besideXl + butSpg;
        immutable float blockYl = _logoYlg + gapBelowLogo
            + rows * rowYl + (rows - 1) * rowGap;
        _logoTopYg = max(logoTopYg, (ylg - ylBelowSigns - blockYl) / 2f);
        immutable float y0 = _logoTopYg + _logoYlg + gapBelowLogo;
        foreach (size_t si, sign; signs) {
            immutable int i = cast (int) si;
            immutable int inRow = i / 3 < rows - 1 ? 3
                : cast (int) signs.length - 3 * (rows - 1);
            immutable float rowXl = inRow * cellXl - butSpg;
            sign.move(xlg / 2f - rowXl / 2f + (i % 3) * cellXl
                + besideXl / 2f, y0 + (i / 3) * (rowYl + rowGap) + aboveYl);
        }
        _single .text = Lang.browserSingleTitle.transl;
        _network.text = Lang.winLobbyTitle.transl;
        _replays.text = Lang.browserReplayTitle.transl;
        _options.text = Lang.optionTitle.transl;
        _exit   .text = Lang.commonExit.transl;
        _single .hotkey = opt.keyMenuMainSingle.value;
        _network.hotkey = opt.keyMenuMainNetwork.value;
        _replays.hotkey = opt.keyMenuMainReplays.value;
        _options.hotkey = opt.keyMenuMainOptions.value;
        _exit   .hotkey = opt.keyMenuExit.value;
        foreach (sign; signs) {
            addChild(sign);
        }
    }

    // Whole-number scale for the sign image: Boards about 160 geoms wide,
    // and three signs side by side must fit the screen.
    int signScale(in int boardXl, in int imageXl)
    {
        int s = max(1, cast (int) (160f * stretchFactor / boardXl));
        while (s > 1 && 3 * (imageXl * s / stretchFactor + butSpg)
            > xlg - 2 * butSpg
        ) {
            --s;
        }
        return s;
    }

    void addLabelNearBottom(in float ygFromBot, in Alfont font, in string s)
    {
        auto l = new Label(new Geom(0, ygFromBot, xlg, 20, From.BOTTOM));
        l.font = font;
        l.text = s;
        addChild(l);
    }

    void addVersioning()
    {
        import std.conv : to;
        addLabelNearBottom(60, djvuM,
            Lang.versioningVersion.transl ~ " " ~ gameVersionForDisplay);
        addLabelNearBottom(41, djvuS,
            Lang.versioningForOperatingSystem.transl ~ " " ~ osAndArch);
        addLabelNearBottom(30, djvuS, allegroDllVersion);
        addLabelNearBottom(20, djvuM, basics.globals.homepageURL);
    }

    void warnAboutMissingMusic()
    {
        void printLine(in float yFromBottom, in string text)
        {
            import basics.alleg5;
            // We want to print in the corner of the screen, but, since we
            // add these labels as children to handle their drawing, must
            // specify position relative to the small window.
            Label l = new Label(new Geom(
                xlg / 2f - screenXlg / 2f + thickg,
                ylg / 2f - screenYlg / 2f + yFromBottom,
                screenXlg, 20, From.BOTTOM_LEFT), text);
            l.color = al_map_rgb_f(0.4, 0.35, 0.3);
            addChild(l);
        }
        int y = 0;
        if (opt.musicEnabled.value && ! dirDataMusic.dirExists) {
            printLine(y + 20, Lang.mainMenuGetMusic.transl);
            printLine(y +  0, musicDownloadURL);
            y += 40;
        }
        if (! hardware.sound.tryInitialize) {
            printLine(y, "Error initializing audio. See data/log.txt");
            y += 20;
        }
    }
}

// A main-menu button that draws the theme's sign image around itself.
private class SignButton : TextButton {
private:
    int _scale; // whole-number scale of the sign image

public:
    this(Geom g, in int scale)
    {
        super(g);
        _scale = scale;
    }

protected:
    override void drawOntoButton()
    {
        super.drawOntoButton();
        import basics.alleg5;
        import std.math : round;
        auto img = gui.theme.sign;
        if (! img) {
            return;
        }
        // Parts of the image overlap the board, e.g., hands holding it.
        auto board = gui.theme.signBoard;
        al_draw_scaled_bitmap(img, 0, 0,
            al_get_bitmap_width(img), al_get_bitmap_height(img),
            round(xs) - board.x * _scale, round(ys) - board.y * _scale,
            al_get_bitmap_width(img) * _scale,
            al_get_bitmap_height(img) * _scale, 0);
    }
}
