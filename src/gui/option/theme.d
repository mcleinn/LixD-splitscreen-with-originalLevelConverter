module gui.option.theme;

/*
 * Choose the menu theme: the built-in look or a folder in local/themes/.
 * With no theme folders, this offers only the built-in look.
 * See file.theme and doc/formats/theme.txt.
 */

import std.algorithm;

import file.language;
import file.option;
import file.theme;
import gui;
import gui.option.base;

class ThemeOption : Option {
private:
    RadioButtons _radio;
    string[] _names; // "" for the built-in look, then the folder names
    int _loaded; // index into _names when we loaded the value

public:
    this(Geom g)
    {
        _names = [""] ~ availableThemeNames();
        g.yl = 20f * (1 + _names.length);
        auto title = new Label(new Geom(0, 0, g.xl, 20),
            Lang.optionMenuTheme.transl);
        super(g, title);
        _radio = new RadioButtons(new Geom(0, 20, g.xl, 20f * _names.length));
        foreach (name; _names) {
            _radio.addChoice(name == ""
                ? Lang.optionMenuThemeBuiltIn.transl : themeTitle(name));
        }
        addChild(_radio);
    }

    // True after saveValue() if the user has chosen a different theme.
    bool changed() const
    {
        return _radio.theChosen != _loaded;
    }

    override void loadValue()
    {
        immutable ptrdiff_t i = _names.countUntil(chosenThemeName);
        // A theme that is chosen but missing on disk shows as built-in.
        _loaded = i < 0 ? 0 : cast (int) i;
        _radio.choose(_loaded);
    }

    override void saveValue()
    {
        if (! changed) {
            // Don't store a theme that was forced from the command line.
            return;
        }
        menuTheme = _names[_radio.theChosen];
        userHasChosenTheme();
    }

    override Lang lang() const { return Lang.optionMenuTheme; }
}
