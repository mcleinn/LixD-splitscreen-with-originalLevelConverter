module hardware.music;

/*
 * Call hardware.sound.initialize() before you call this module's drawMusic.
 *
 * All functions in hardware.music are safe to call even when audio hasn't
 * yet been initiailized or audio initialization has failed. You merely won't
 * hear anything, but it's no error.
 */

import std.algorithm;
import std.range;

import basics.alleg5;
import glo = basics.globals;
import file.filename;
import file.io;
import file.log;
import file.theme;
import opt = file.option.allopts;
import hardware.sound;

struct Music {
    Filename fn; // Should never be null.
    bool atAll; // if false, don't play the music and ignore other fields.
    int dbfs; // if atAll, play the music at this dB from full scale.
}

Music theMusicFor(in Filename fn) nothrow @safe @nogc
{
    return Music(fn, opt.musicEnabled.value, opt.musicDecibels.value);
}

Music theMenuMusic() nothrow @safe @nogc
{
    // A menu theme may bring its own menu music, see doc/formats/theme.txt.
    return theMusicFor(activeTheme && activeTheme.menuMusic
        ? activeTheme.menuMusic : glo.fileMusicMenu);
}

Music someRandomMusic()
{
    return theMusicFor(someRandomFilenameFromTheMusicDir);
}

// Suggest that the given music be played. If the filename is null or the
// file doesn't exist on disk, a random music plays instead.
// If the file is unplayable, stop all music and don't play anything.
void playMusic(in Music m)
{
    ensurePlaying(m);
}

void stopMusic()
{
    if (! _music) {
        return;
    }
    assert (isAudioInitialized(), "we should land here only if we have"
        ~ " already called sound.tryInitialize before and it succeeded");
    al_destroy_audio_stream(_music);
    _music = null;
    _current = null;
}

bool isMusicPlaying() { return _music !is null; }

/*
 * Developer-only, --music-probe (doc/cmdargs.txt): music plays into a mixer of
 * its own whose output is measured; the default mixer gets gain 0, so nothing
 * reaches the speakers. probeLog() writes the measurement to the log once per
 * second while music plays. Call enableProbe() before audio is initialized.
 */
void enableProbe() { _probeWanted = true; }

void probeLog()
{
    if (! _probeWanted || ! tryInitialize()) {
        return;
    }
    if (! _probeMixer) {
        ALLEGRO_MIXER* master = al_get_default_mixer();
        _probeMixer = al_create_mixer(al_get_mixer_frequency(master),
            ALLEGRO_AUDIO_DEPTH.ALLEGRO_AUDIO_DEPTH_FLOAT32,
            ALLEGRO_CHANNEL_CONF.ALLEGRO_CHANNEL_CONF_2);
        if (! _probeMixer || ! al_attach_mixer_to_mixer(_probeMixer, master)
            || ! al_set_mixer_postprocess_callback(_probeMixer, &probeCallback,
                null)
        ) {
            log("Music probe: can't create the measuring mixer");
            _probeWanted = false;
            return;
        }
        al_set_mixer_gain(master, 0f);
        log("Music probe: on, speakers muted");
        if (_music) {
            al_detach_audio_stream(_music);
            attachMusic();
        }
    }
    immutable frames = atomicLoad(_probeFrames);
    if (frames < al_get_mixer_frequency(_probeMixer)) {
        return;
    }
    import std.math : sqrt;
    logf("Music probe: `%s', gain %d dB, %.2f s since start: peak %.4f,"
        ~ " rms %.4f, L/R correlation %.2f%s",
        _current ? _current.rootless : "(none)",
        _currentDbfs, atomicLoad(_probeTotal) * 1.0
        / al_get_mixer_frequency(_probeMixer), atomicLoad(_probePeak),
        sqrt(atomicLoad(_probeSumSq) / (2.0 * frames)),
        atomicLoad(_probeLR) / (sqrt(atomicLoad(_probeLL)
            * atomicLoad(_probeRR)) + 1e-12),
        _matrixOn ? ", Amiga stereo mix" : "");
    atomicStore(_probeLL, 0.0);
    atomicStore(_probeRR, 0.0);
    atomicStore(_probeLR, 0.0);
    atomicStore(_probeFrames, 0L);
    atomicStore(_probePeak, 0.0);
    atomicStore(_probeSumSq, 0.0);
}
void deinitialize() { stopMusic(); }



///////////////////////////////////////////////////////////////////////////////
private: /////////////////////////////////////////////////////////////: private
///////////////////////////////////////////////////////////////////////////////



ALLEGRO_AUDIO_STREAM *_music = null; // Null if and only if ! _playing.atAll.

import core.atomic;
bool _probeWanted;
ALLEGRO_MIXER* _probeMixer; // null unless --music-probe
shared long _probeFrames; // frames measured since the last probeLog
shared long _probeTotal; // frames measured since the music started
shared double _probePeak = 0;
shared double _probeSumSq = 0;
shared double _probeLL = 0, _probeRR = 0, _probeLR = 0; // for L/R correlation

extern (C) void probeCallback(void* buf, uint samples, void*) nothrow @nogc
{
    const f = cast(float*) buf;
    double pk = atomicLoad(_probePeak), ss = 0;
    double ll = 0, rr = 0, lr = 0;
    foreach (i; 0 .. 2 * samples) {
        immutable a = f[i] < 0 ? -f[i] : f[i];
        if (a > pk) pk = a;
        ss += f[i] * f[i];
    }
    foreach (i; 0 .. samples) {
        ll += f[2 * i] * f[2 * i];
        rr += f[2 * i + 1] * f[2 * i + 1];
        lr += f[2 * i] * f[2 * i + 1];
    }
    atomicOp!"+="(_probeLL, ll);
    atomicOp!"+="(_probeRR, rr);
    atomicOp!"+="(_probeLR, lr);
    atomicStore(_probePeak, pk);
    atomicOp!"+="(_probeSumSq, ss);
    atomicOp!"+="(_probeFrames, cast(long) samples);
    atomicOp!"+="(_probeTotal, cast(long) samples);
}
MutFilename _current; // Null if _music is null.
int _currentDbfs;

void ensurePlaying(in Music wanted)
{
    if (! wanted.atAll || ! tryInitialize) {
        stopMusic();
        return;
    }
    if (_current is null || _current.rootlessNoExt != wanted.fn.rootlessNoExt){
        playFromBeginning(wanted.fn.thisOrRandomIfIsIsBad);
        forceGain(wanted.dbfs);
        return;
    }
    if (_currentDbfs != wanted.dbfs) {
        forceGain(wanted.dbfs);
    }
}

Filename thisOrRandomIfIsIsBad(in Filename sug)
{
    if (sug is null) {
        return someRandomFilenameFromTheMusicDir();
    }
    if (sug.extension.length && sug.fileExists) {
        return sug; // E.g., a theme's menu music outside the music dir
    }
    /*
     * Re-find (sug) in a full-tree search.
     * Reason: (sug) might be extensionless, e.g., the menu music constant
     * or a music hint from a level. Output here: Always an extensionful fn.
     */
    import std.array : array;
    auto files = glo.dirDataMusic.findTree()
        .filter!(fn => fn.rootlessNoExt == sug.rootlessNoExt).array;
    if (files.empty) {
        return someRandomFilenameFromTheMusicDir();
    }
    // Several files of that name, e.g., tim1.ogg and tim1.it: Choose by
    // extensionRank, then alphabetically. See doc/formats/level.txt, $MUSIC.
    return files.sort!((a, b) => extensionRank(a) < extensionRank(b),
        SwapStrategy.stable).front;
}

// Recordings before modules. Unknown extensions last.
int extensionRank(in Filename fn)
{
    import std.uni : toLower;
    enum order = [".ogg", ".opus", ".flac", ".wav", ".mp3",
                  ".it", ".xm", ".s3m", ".mod"];
    immutable i = order.countUntil(fn.extension.toLower);
    return i < 0 ? cast (int) order.length : cast (int) i;
}

bool isGoodRandomChoice(in Filename next)
{
    if (next is null || next.rootlessNoExt == glo.fileMusicMenu.rootlessNoExt){
        return false;
    }
    if (next.extension == ".txt") {
        return false; // A readme in the music dir, no music
    }
    return _current is null || next.rootlessNoExt != _current.rootlessNoExt;
}

// Choose a random non-menu music from this. No suggestion.
// But avoid the currently-playing music.
Filename someRandomFilenameFromTheMusicDir()
{
    auto files = glo.dirDataMusic.findTree();
    if (files.empty) {
        return null;
    }
    import std.random : uniform;
    auto good = files.save.filter!isGoodRandomChoice;
    return good.empty
        ? files.drop(uniform(0, files.save.walkLength)).front
        : good.drop(uniform(0, good.save.walkLength)).front;
}

void playFromBeginning(in Filename next)
{
    stopMusic();
    if (next is null)
        return;
    assert (isAudioInitialized(), "we should land here only if we have"
        ~ " already called sound.tryInitialize before and it succeeded");
    _music = al_load_audio_stream(next.stringForReading.toStringz, 3, 1024);
    if (_music) {
        _current = next;
        al_set_audio_stream_playmode(_music,
            ALLEGRO_PLAYMODE.ALLEGRO_PLAYMODE_LOOP);
        attachMusic();
        logf("Music: playing `%s'%s.", next.rootless,
            _matrixOn ? " with the Amiga stereo mix" : "");
        atomicStore(_probeTotal, 0L);
    }
    else {
        _current = null;
        logfMusicOnce("Unplayable music `%s'.", next);
        logAllegroSupportsFormat();
    }
}

/*
 * Amiga stereo mix for tracker modules (option musicAmigaStereo, default on).
 * Paula pans voices hard left/right; recordings of Amiga music made with PC
 * players (e.g., DeliPlayer) mix each side into the other, inverted:
 * out = a * own side - b * other side, measured a = 0.62, b = 0.31 on 28
 * recordings of the Lemmings soundtrack. Converted modules sound right only
 * with that mix. We keep the ratio 2:1 and scale so that uncorrelated left and
 * right keep their loudness: a^2 + b^2 = 1, times Allegro's own 1/sqrt(2) for
 * a stereo stream in a stereo mixer, so the loudness stays as without the mix:
 * a = 0.632, b = 0.316 (by coincidence the measured values). Recordings (.ogg,
 * ...) already carry their mix and play untouched.
 * Allegro 5.2.11, measured: a custom channel matrix ignores the stream gain,
 * al_set_audio_stream_gain() afterwards replaces the custom matrix with the
 * default one, and (re)attaching resets it. Therefore the gain goes into the
 * matrix, and setMatrix() runs after every attach and every gain change.
 */
enum float amigaOwn = 0.6325f; // 2 / sqrt(10)
enum float amigaOther = 0.3162f; // 1 / sqrt(10)
bool _matrixOn; // the current stream got the Amiga stereo mix
float _matrixGain = 1f; // music gain folded into the matrix

extern (C) nothrow @nogc bool al_set_audio_stream_channel_matrix(
    ALLEGRO_AUDIO_STREAM* stream, const(float)* matrix);

bool isTrackerModule(in Filename fn)
{
    import std.uni : toLower;
    return fn !is null && [".it", ".xm", ".s3m", ".mod"]
        .canFind(fn.extension.toLower);
}

void attachMusic()
{
    al_attach_audio_stream_to_mixer(_music, _probeMixer
        ? _probeMixer : al_get_default_mixer());
    _matrixOn = false;
    if (opt.musicAmigaStereo.value && isTrackerModule(_current)) {
        _matrixOn = setMatrix();
        if (! _matrixOn) {
            log("Music: can't set the Amiga stereo mix, playing it hard-panned");
            al_set_audio_stream_gain(_music, _matrixGain);
        }
    }
}

bool setMatrix()
{
    // Rows: output left, right. Columns: stream left, right. Symmetric.
    immutable float own = amigaOwn * _matrixGain;
    immutable float other = -amigaOther * _matrixGain;
    float[4] matrix = [own, other, other, own];
    return al_set_audio_stream_channel_matrix(_music, matrix.ptr);
}

void forceGain(in int wantedDbfs)
{
    if (! _music) {
        return;
    }
    assert (isAudioInitialized(), "we should land here only if we have"
        ~ " already called sound.tryInitialize before and it succeeded");
    _matrixGain = dbToGain(wantedDbfs);
    if (! _matrixOn || ! setMatrix()) {
        al_set_audio_stream_gain(_music, _matrixGain);
    }
    _currentDbfs = wantedDbfs;
}

/*
 * formatStr should have exactly one argument %s and no other arguments.
 * We will call logf exactly when we haven't called it for that file yet.
 * We suppose that we only ever have to log one message per file, even if
 * there are several messages that hardware.music can log.
 */
void logfMusicOnce(in string formatStr, Filename fn)
{
    static bool[Filename] alreadyLogged;
    if (! fn || fn in alreadyLogged)
        return;
    alreadyLogged[fn] = true;
    logf(formatStr, fn.rootless);
}
