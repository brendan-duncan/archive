import 'dart:io';

/// The mode to store for a file or directory with [stat]. Windows has no Unix
/// mode and dart:io reports 0666, or 0777 for a directory or an .exe, which
/// would extract as writable by everyone on Linux and macOS. Group and others
/// lose write there, as with the usual umask
int diskMode(FileStat stat) =>
    Platform.isWindows ? stat.mode & ~0x12 : stat.mode;
