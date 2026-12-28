// Shuts the network for this process, for good and for everything it starts.
//
// MLX holds code for sockets that only its distributed mode uses. Nothing here
// calls it, and after this nothing could: macOS itself refuses every socket.
// Returns 0 when the network is shut. A lesson must not begin otherwise.
#ifndef LESSON_QUIET_H
#define LESSON_QUIET_H

int lesson_shut_network(void);

#endif
