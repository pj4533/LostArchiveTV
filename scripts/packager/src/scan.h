// Finds a place in the middle of a container that has no usable index.
#ifndef PACKAGER_SCAN_H
#define PACKAGER_SCAN_H

#include "internal.h"

/// Whether a search can begin at any byte of this container.
bool scan_knows(const packager_session *s);
/// Whether that is the only way that works.
bool scan_must(const packager_session *s);
/// Makes the reader go on at the first packet, tag or cluster from `byte` on. PACKAGER_END when none follows.
packager_result scan_go(packager_session *s, int64_t byte);

#endif
