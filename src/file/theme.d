module file.theme;

/*
 * Menu themes: Optional folders local/themes/<name>/ with a definition file
 * theme.txt and image/sound files next to it. See doc/formats/theme.txt.
 *
 * This module only finds and parses theme definitions. It loads no images
 * and no sounds; gui.theme and hardware.sound do that. graphic.color asks
 * activeTheme() for colors.
 *
 * Without theme folders, or with the empty theme name (the built-in look),
 * activeTheme() is null and nobody changes behavior.
 */

import std.algorithm;
import std.array;
import std.conv;
import std.string;

import file.filename;
import file.io;
import file.log;
import opt = file.option.allopts;

immutable string dirThemes = "local/themes/";
immutable string themeDefinitionBasename = "theme.txt";

struct ThemeColor {
    bool isSet;
    ubyte r, g, b;
}

enum BackgroundMode { tile, center, cover }

final class Theme {
    string name; // Folder name below local/themes/
    string title; // For the options menu. Defaults to name.

    MutFilename background;
    BackgroundMode backgroundMode = BackgroundMode.tile;
    int backgroundScale; // 0 = automatic integer scaling with the GUI
    ThemeColor backgroundBorder; // Around a centered background

    MutFilename logo;
    // Drawn around each main-menu button, e.g., somebody holding a sign.
    // The button covers the board rectangle (in image pixels) of this image.
    MutFilename sign;
    int signBoardX, signBoardY, signBoardXl, signBoardYl;
    MutFilename windowFill; // Tiled behind window contents
    MutFilename windowFrame; // Nine-slice frame drawn around windows
    MutFilename titleBar; // Nine-slice behind window titles
    MutFilename button; // Nine-slice button faces
    MutFilename buttonOn;
    MutFilename buttonDown;
    int frameBorder = 4; // Nine-slice border thickness in image pixels
    MutFilename titleFont; // Bitmap font, 16 columns of cells from ' '

    ThemeColor colorBase; // Replaces the user's GUI color
    ThemeColor colorText;
    ThemeColor colorTextOn;
    ThemeColor colorTextDark;
    ThemeColor colorShadow;
    ThemeColor colorTitle;

    MutFilename[string] sounds; // Key: Sound enum name in upper case
    MutFilename menuMusic;
}

/*
 * The theme in effect now, or null for the built-in look.
 * activateChosenTheme() changes this.
 */
const(Theme) activeTheme() nothrow @nogc @safe { return _active; }

/*
 * Incremented whenever activateChosenTheme() runs. Modules that cache
 * theme resources compare this with the generation that they loaded.
 */
int themeGeneration() nothrow @nogc @safe { return _generation; }

// From the command line: Use this theme for this session without saving.
void forceThemeForThisSession(string name)
{
    _sessionOverride = name;
    _hasSessionOverride = name !is null;
}

// The name that the options menu should show as chosen.
string chosenThemeName()
{
    if (_hasSessionOverride) {
        return _sessionOverride;
    }
    return opt.menuTheme is null ? "" : opt.menuTheme.value;
}

// The options menu has stored a new choice in the user option.
void userHasChosenTheme()
{
    _hasSessionOverride = false;
    _sessionOverride = null;
}

// Name of every theme folder with a definition file, sorted.
string[] availableThemeNames()
{
    try {
        auto dir = new VfsFilename(dirThemes);
        if (! dir.dirExists) {
            return [];
        }
        return dir.findDirs()
            .map!(d => d.dirInnermost.chomp("/"))
            .filter!(n => isGoodThemeName(n)
                && new VfsFilename(dirThemes ~ n ~ "/"
                ~ themeDefinitionBasename).fileExists)
            .array
            .sort
            .release;
    }
    catch (Exception e) {
        logf("Themes: Can't list %s: %s", dirThemes, e.msg);
        return [];
    }
}

// Title to show for a theme name, reading only its $TITLE.
string themeTitle(string name)
{
    if (name == "") {
        return "";
    }
    const(Theme) th = parseTheme(name, false);
    return th is null ? name : th.title;
}

/*
 * Parse the chosen theme and make it active. On any problem, log and
 * fall back to the built-in look. Callers must reload what depends on
 * colors, images, or sounds; gui.theme.applyChosenTheme() does that.
 */
void activateChosenTheme()
{
    ++_generation;
    immutable string name = chosenThemeName();
    if (name == "") {
        if (_active !is null) {
            log("Theme: built-in look");
        }
        _active = null;
        return;
    }
    _active = parseTheme(name, true);
    if (_active is null) {
        logf("Theme `%s': Can't use it, falling back to the built-in look.",
            name);
    }
    else {
        logf("Theme `%s' (%s) is active.", _active.name, _active.title);
    }
}

///////////////////////////////////////////////////////////////////////////////
private: //////////////////////////////////////////////////////////////////////
///////////////////////////////////////////////////////////////////////////////

Theme _active;
int _generation;
string _sessionOverride;
bool _hasSessionOverride;

bool isGoodThemeName(in string n) pure @safe
{
    return n.length > 0 && ! n.canFind('/') && ! n.canFind('\\')
        && ! n.startsWith(".");
}

Theme parseTheme(in string name, in bool verbose)
{
    if (! isGoodThemeName(name)) {
        logf("Theme `%s': Bad theme name.", name);
        return null;
    }
    immutable string dir = dirThemes ~ name ~ "/";
    auto defFile = new VfsFilename(dir ~ themeDefinitionBasename);
    IoLine[] lines;
    try {
        lines = fillVectorFromFile(defFile);
    }
    catch (Exception e) {
        logf("Theme `%s': Can't read %s: %s", name, defFile.rootless, e.msg);
        return null;
    }
    auto th = new Theme;
    th.name = name;
    th.title = name;

    void complain(in IoLine i, in string why)
    {
        if (verbose) {
            logf("Theme `%s': %s: Ignoring `%s'", name, why, i.toString);
        }
    }

    Filename fileOrNull(in IoLine i)
    {
        immutable string base = i.text2.strip;
        if (base.length == 0 || base.canFind("..") || base.canFind('\\')
            || base.startsWith("/")
        ) {
            complain(i, "Bad file name");
            return null;
        }
        auto fn = new VfsFilename(dir ~ base);
        if (! fn.fileExists) {
            complain(i, "Missing file " ~ fn.rootless);
            return null;
        }
        return fn;
    }

    ThemeColor colorOrUnset(in IoLine i)
    {
        string s = i.text2.strip;
        if (s.startsWith("#")) {
            s = s[1 .. $];
        }
        try {
            if (s.length == 6) {
                immutable uint rgb = s.to!uint(16);
                return ThemeColor(true, (rgb >> 16) & 0xFF,
                    (rgb >> 8) & 0xFF, rgb & 0xFF);
            }
        }
        catch (Exception) {}
        complain(i, "Expected a color like 6080B0");
        return ThemeColor();
    }

    foreach (i; lines) {
        if (i.type == '#') {
            switch (i.text1) {
            case "BACKGROUND_SCALE":
                th.backgroundScale = clamp(i.nr1, 0, 16);
                break;
            case "FRAME_BORDER":
                th.frameBorder = clamp(i.nr1, 1, 64);
                break;
            case "SIGN_BOARD_X": th.signBoardX = i.nr1; break;
            case "SIGN_BOARD_Y": th.signBoardY = i.nr1; break;
            case "SIGN_BOARD_XL": th.signBoardXl = i.nr1; break;
            case "SIGN_BOARD_YL": th.signBoardYl = i.nr1; break;
            default:
                complain(i, "Unknown key");
            }
            continue;
        }
        if (i.type == 0) {
            continue; // Comments and empty lines
        }
        if (i.type != '$') {
            complain(i, "Expected $KEY value or #KEY number");
            continue;
        }
        if (i.text1.startsWith("SOUND_") && i.text1.length > 6) {
            if (auto fn = fileOrNull(i)) {
                th.sounds[i.text1[6 .. $]] = fn;
            }
            continue;
        }
        switch (i.text1) {
        case "TITLE":
            if (i.text2.strip.length) {
                th.title = i.text2.strip;
            }
            break;
        case "BACKGROUND": th.background = fileOrNull(i); break;
        case "BACKGROUND_MODE":
            switch (i.text2.strip) {
                case "tile": th.backgroundMode = BackgroundMode.tile; break;
                case "center": th.backgroundMode = BackgroundMode.center; break;
                case "cover": th.backgroundMode = BackgroundMode.cover; break;
                default: complain(i, "Expected tile, center, or cover");
            }
            break;
        case "BACKGROUND_BORDER": th.backgroundBorder = colorOrUnset(i); break;
        case "LOGO": th.logo = fileOrNull(i); break;
        case "SIGN": th.sign = fileOrNull(i); break;
        case "WINDOW_FILL": th.windowFill = fileOrNull(i); break;
        case "WINDOW_FRAME": th.windowFrame = fileOrNull(i); break;
        case "TITLE_BAR": th.titleBar = fileOrNull(i); break;
        case "BUTTON": th.button = fileOrNull(i); break;
        case "BUTTON_ON": th.buttonOn = fileOrNull(i); break;
        case "BUTTON_DOWN": th.buttonDown = fileOrNull(i); break;
        case "TITLE_FONT": th.titleFont = fileOrNull(i); break;
        case "COLOR_BASE": th.colorBase = colorOrUnset(i); break;
        case "COLOR_TEXT": th.colorText = colorOrUnset(i); break;
        case "COLOR_TEXT_ON": th.colorTextOn = colorOrUnset(i); break;
        case "COLOR_TEXT_DARK": th.colorTextDark = colorOrUnset(i); break;
        case "COLOR_SHADOW": th.colorShadow = colorOrUnset(i); break;
        case "COLOR_TITLE": th.colorTitle = colorOrUnset(i); break;
        case "MENU_MUSIC": th.menuMusic = fileOrNull(i); break;
        default:
            complain(i, "Unknown key");
        }
    }
    return th;
}
