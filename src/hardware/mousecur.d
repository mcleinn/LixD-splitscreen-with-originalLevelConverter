module hardware.mousecur;

/*
 * This is only for the drawable mouse cursor.
 *
 * To read mouse input, look at the module hardware.mouse instead.
 *
 * There are two Stamps: The main cursor and the sidekick graphic.
 * The sidekick graphic exists throughout, even if it's usually in its
 * empty frame (0, 0).
 *
 * Multi-mouse mode: Each mouse player has its own shape, arrows, and
 * sidekick. want() affects the current mouse player (see hardware.mouse).
 */

import basics.rect;
import file.log;
import graphic.cutbit;
import graphic.internal;
static import hardware.mouse;

public MouseCursor mouseCursor;

struct MouseCursor {
private:
    Shape[hardware.mouse.maxMousePlayers] _shape;
    Arrows[hardware.mouse.maxMousePlayers] _arrows;
    Sidekick[hardware.mouse.maxMousePlayers] _sidekick;

public:
    enum Shape : int {
        crosshair,
        openSquare,
        trashcan,
    }

    enum Arrows : int {
        none,
        left,
        right,
        scroll,
    }

    enum Sidekick : int {
        none,
        scissors,
        insert,
        unused,
        letterR,
    }

    nothrow @safe @nogc {
        void want(in Shape s) { _shape[pl] = s; }
        void want(in Arrows a) { _arrows[pl] = a; }
        void want(in Sidekick s) { _sidekick[pl] = s; }
    }

    // For all mouse players: Only the game asks for more than a crosshair.
    void wantPlainCrosshair() pure nothrow @safe @nogc
    {
        _shape[] = Shape.crosshair;
        _arrows[] = Arrows.none;
        _sidekick[] = Sidekick.none;
    }

    void draw()
    {
        // Multi-mouse mode: Tint the other players to tell them apart.
        // Same order as the teams of a local battle: blue, yellow, green.
        import basics.alleg5 : Alcol;
        static immutable Alcol[3] tints = [
            Alcol(0.3, 0.7, 1, 1), Alcol(1, 0.9, 0.3, 1),
            Alcol(0.4, 1, 0.4, 1)];
        foreach_reverse (int i; 0 .. hardware.mouse.numMousePlayers) {
            // While players claim devices, nothing moves an unclaimed cursor.
            if (! hardware.mouse.mousePlayerHasDevice(i)) {
                continue;
            }
            drawFor(i, i == 0 ? Alcol(1, 1, 1, 1)
                : tints[(i + tints.length - 1) % tints.length]);
        }
    }

private:
    static int pl() nothrow @safe @nogc
    {
        return hardware.mouse.currentMousePlayer;
    }

    void drawFor(in int i, in Alcol tint) const
    {
        const(Cutbit) mainCursor = InternalImage.mouseMain.toCutbit;
        const(Cutbit) sideCursor = InternalImage.mouseSidekick.toCutbit;
        immutable mainP = hardware.mouse.mousePlayerOnScreen(i) + Point(
            - mainCursor.xl/2 + 1, - mainCursor.yl/2 + 1);
        immutable sideP = mainP + mainCursor.len + Point(1, -sideCursor.yl);
        mainCursor.drawToCurrentAlbitNotTorbit(mainP,
            mainXf(i), mainYf(i), tint);
        sideCursor.drawToCurrentAlbitNotTorbit(sideP, _sidekick[i], 0, tint);
    }

    int mainXf(in int i) const pure nothrow @safe @nogc
    {
        final switch (_shape[i]) {
            case Shape.crosshair: return _arrows[i];
            case Shape.openSquare: return _arrows[i];
            case Shape.trashcan: return 1;
        }
    }

    int mainYf(in int i) const pure nothrow @safe @nogc
    {
        return _shape[i]; // Happens to work. Change to switch if not.
    }
}
