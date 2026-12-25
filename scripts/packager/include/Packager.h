// The C side of the packager. This is all that Swift sees of it.
#ifndef PACKAGER_H
#define PACKAGER_H

/// The licence of FFmpeg as it was built, its configure line, the versions, and every reader and
/// decoder inside, one kind per line. The text lives as long as the app.
const char *packager_configuration(void);

#endif
