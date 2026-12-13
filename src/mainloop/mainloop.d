module mainloop.mainloop;

/* This class supervises all the major menus and browsers, game, and editor,
 * which are members of this class.
 *
 * To kill the game at any time, hit Shift + ESC.
 * This breaks straight out of the main loop. Unsaved data is lost.
 *
 * How to use this class: Instantiate, run mainLoop() once, and then
 * exit the program when that function is done.
 */

import core.memory;

import basics.cmdargs;
import basics.alleg5;
import basics.globals;
import file.filename; // running levels from the command-line
import file.key.key;
import hardware.display;
import hardware.keyboard;
import hardware.mousecur;
import game.core.splittest;
import mainloop.flowtest;
import mainloop.topscrn.base;

static import file.log;
static import gui;
static import hardware.keyboard;
static import hardware.mouse;
static import hardware.music;
static import hardware.sound;
static import mainloop.topscrn.first;

class MainLoop {
private:
    TopLevelScreen screen;

public:
    this(in Cmdargs cmdargs)
    {
        auto args = cmdargs.fileArgs;
        if (cmdargs.splitScreenSelfTest != "" && (cmdargs.multiMouse
            || cmdargs.splitScreenSelfTest == "flow")
        ) {
            enableSplitScreenSelfTest(cmdargs.splitScreenSelfTest);
        }
        screen = args.length == 0
            ? mainloop.topscrn.first.createFirstScreen()
            : mainloop.topscrn.first.createGameFromCmdargs(cmdargs);
    }

    void mainLoop()
    {
        try while (true) {
            immutable lastTick = timerTicks;
            if (calc_returnsTrueIfWeShouldExitApp()) {
                break;
            }
            draw();
            while (lastTick == timerTicks)
                al_rest(0.001);
        }
        catch (Throwable uncaught) {
            if (screen !is null)
                screen.emergencySave();
            /*
             * Log before the message box: Whoever kills a process that waits
             * in the message box (e.g., a test that runs out of time) would
             * otherwise lose the reason. The self-test has nobody to click.
             */
            file.log.log("Main loop: uncaught Throwable, terminating:");
            foreach (thr; uncaught) {
                file.log.logf("    %s:%d: %s", thr.file, thr.line, thr.msg);
            }
            if (! splitScreenSelfTestIsOn) {
                file.log.showMessageBoxOnWindows(uncaught);
            }
            file.log.logThenRethrowToTerminate(uncaught);
        }
        kill();
    }

    private void kill()
    {
        if (screen) {
            screen.dispose();
            screen = null;
        }
        core.memory.GC.collect();
        core.memory.GC.minimize();
    }

    private bool calc_returnsTrueIfWeShouldExitApp()
    {
        mouseCursor.wantPlainCrosshair();

        hardware.display .calc();
        hardware.mouse   .calc();
        hardware.keyboard.calc();
        flowSelfTestBeforeInput(screen); // nop unless developer test
        splitScreenSelfTestInjectInput(); // nop unless developer test

        // Log why we exit: An exit without a reason in the log is a riddle.
        if (hardware.display.displayCloseWasClicked()) {
            file.log.log("Main loop: exit, the window was closed");
            return true;
        }
        if (shiftHeld && Key.byA5KeyId(ALLEGRO_KEY_ESCAPE).wasTapped) {
            file.log.log("Main loop: exit, Shift+Esc");
            return true;
        }
        if (splitScreenSelfTestWantsExit) {
            return true;
        }
        gui.calc(); // Will also calc the screen that is registered as Elder
        if (screen.done) {
            if (screen.proposesToExitApp) {
                return true;
            }
            auto temp = screen.nextTopLevelScreen;
            kill();
            screen = temp;
        }
        return false;
    }

    private void draw()
    {
        gui.draw(); // Will also draw the screen that is registered as Elder
        if (screen.proposesToDrawMouseCursor) {
            mouseCursor.draw();
        }
        hardware.sound.draw();
        hardware.music.probeLog();
        splitScreenSelfTestAfterDraw(); // nop unless developer test
        flip_display();
        takeScreenshot();
    }

    private void takeScreenshot()
    {
        import file.option;
        import hardware.scrshot;
        if (! keyScreenshot.wasTapped) {
            return;
        }
        hardware.scrshot.takeScreenshot(screen.filenamePrefixForScreenshot);
    }
}
// end class MainLoop
