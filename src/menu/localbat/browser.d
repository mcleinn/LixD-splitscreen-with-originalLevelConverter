module menu.localbat.browser;

/*
 * Choose a level for the local battle (several mice on one computer).
 * Like the level browser of the network lobby, but from the main menu, and
 * only levels for 2 or more players can start.
 */

import basics.globals;
import opt = file.option.allopts;
import file.language;
import file.filename;
import gui;
import gui.picker;
import level.level;
import menu.browser.frommain;

class BrowserLocalBattle : BrowserCalledFromMainMenu {
private:
    Level _levelRecent;
    LabelTwo _numPlayers;
    Label _needsTwoTeams;

public:
    this()
    {
        super(Lang.localBattleBrowserTitle.transl, dirLevelsNetwork,
            ylOfNameplateForLevels, super.pickerConfig());
        _numPlayers = new LabelTwo(new Geom(infoX, trophyLineY, infoXl, 20),
            Lang.previewLevelMultiIntendedNumPlayers.transl);
        _numPlayers.setUndrawBeforeDraw();
        _needsTwoTeams = new Label(new Geom(infoX, trophyLineY + 20,
            infoXl, 20), Lang.localBattleNeedsTwoTeams.transl);
        _needsTwoTeams.undrawBeforeDraw = true;
        addChildren(_numPlayers, _needsTwoTeams);
        scope (success)
            super.highlight(opt.localBattleLastLevel.value);
    }

    override @property inout(Level) levelRecent() inout
    {
        return _levelRecent;
    }

    static bool canStart(in Level lev)
    {
        return lev !is null && lev.playable
            && lev.intendedNumberOfPlayers >= 2;
    }

protected:
    override void onHighlightNone()
    {
        _levelRecent = null;
        _numPlayers.hide();
        _needsTwoTeams.hide();
        previewNone();
    }

    override void onHighlight(Filename fn)
    in { assert (fn, "call onHighlightNone() instead"); }
    do {
        _levelRecent = new Level(fileRecent);
        preview(_levelRecent);
        _numPlayers.show();
        _numPlayers.value = _levelRecent.intendedNumberOfPlayers;
        _needsTwoTeams.shown = _levelRecent.playable
            && ! canStart(_levelRecent);
    }

    override void onPlay(Filename fn)
    {
        assert (fileRecent  !is null);
        assert (_levelRecent !is null);
        if (! canStart(_levelRecent)) {
            return; // _needsTwoTeams explains this already.
        }
        opt.localBattleLastLevel = fileRecent;
        gotoGame = true;
    }
}
