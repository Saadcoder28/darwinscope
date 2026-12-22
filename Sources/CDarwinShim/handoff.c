#include "CDarwinShim.h"

#include <errno.h>
#include <fcntl.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <spawn.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>

enum { HANDOFF_ID = 0x4453434f, REPLY_TIMEOUT_MS = 5000 };

// Tells a test program that its bootstrap port is a profiler's. Without it, the program would offer
// its task port to launchd.
#define LAUNCHED_BY_PROFILER "DARWINSCOPE_TARGET"

// Both directions carry one port: the task port one way, the real bootstrap port the other.
typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
} port_message;

typedef struct {
    port_message message;
    // Room for the trailer, and for other messages that arrive first and are discarded.
    uint8_t rest[1024];
} receive_buffer;

static kern_return_t send_port(mach_port_t to, mach_msg_type_name_t disposition, mach_port_t reply, mach_port_t port) {
    port_message message = {
        .header = {
            .msgh_bits = MACH_MSGH_BITS_SET(disposition, reply ? MACH_MSG_TYPE_MAKE_SEND_ONCE : 0, 0, MACH_MSGH_BITS_COMPLEX),
            .msgh_size = sizeof(message),
            .msgh_remote_port = to,
            .msgh_local_port = reply,
            .msgh_id = HANDOFF_ID,
        },
        .body = {.msgh_descriptor_count = 1},
        .port = {.name = port, .disposition = MACH_MSG_TYPE_COPY_SEND, .type = MACH_MSG_PORT_DESCRIPTOR},
    };
    return mach_msg(&message.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof(message), 0, MACH_PORT_NULL,
                    REPLY_TIMEOUT_MS, MACH_PORT_NULL);
}

static uint64_t now_ms(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000; }

// Waits for a hand-over message, discarding anything else.
static kern_return_t receive_port(mach_port_t from, uint32_t timeout_ms, receive_buffer *buffer) {
    uint64_t deadline = now_ms() + timeout_ms;
    for (;;) {
        uint64_t now = now_ms();
        if (now >= deadline) return MACH_RCV_TIMED_OUT;
        kern_return_t status = mach_msg(&buffer->message.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof(*buffer),
                                        from, (mach_msg_timeout_t)(deadline - now), MACH_PORT_NULL);
        if (status == MACH_RCV_TOO_LARGE) continue;
        if (status != KERN_SUCCESS) return status;
        mach_msg_header_t *header = &buffer->message.header;
        if (header->msgh_id == HANDOFF_ID && (header->msgh_bits & MACH_MSGH_BITS_COMPLEX) &&
            header->msgh_size == sizeof(port_message) && buffer->message.body.msgh_descriptor_count == 1 &&
            buffer->message.port.type == MACH_MSG_PORT_DESCRIPTOR) {
            return KERN_SUCCESS;
        }
        mach_msg_destroy(header);
    }
}

kern_return_t ds_hand_over_task(void) {
    if (!getenv(LAUNCHED_BY_PROFILER)) return KERN_NOT_SUPPORTED;
    // The profiler puts its own port where the bootstrap port normally is, and the reply brings
    // the real one, so that system services work afterwards.
    mach_port_t profiler = MACH_PORT_NULL, reply = MACH_PORT_NULL;
    kern_return_t status = task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &profiler);
    if (status != KERN_SUCCESS) return status;
    status = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply);
    if (status != KERN_SUCCESS) return status;

    receive_buffer buffer;
    status = send_port(profiler, MACH_MSG_TYPE_COPY_SEND, reply, mach_task_self());
    if (status == KERN_SUCCESS) status = receive_port(reply, REPLY_TIMEOUT_MS, &buffer);
    if (status == KERN_SUCCESS) {
        bootstrap_port = buffer.message.port.name;
        status = task_set_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, bootstrap_port);
    }
    mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
    return status;
}

static int spawn(const char *path, char *const argv[], int output_fd, mach_port_t port, pid_t *pid) {
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    int error = posix_spawnattr_init(&attributes);
    if (error) return error;
    error = posix_spawn_file_actions_init(&actions);
    if (error) {
        posix_spawnattr_destroy(&attributes);
        return error;
    }
    char *const environment[] = {LAUNCHED_BY_PROFILER "=1", NULL};
    // Only the three standard descriptors reach the program.
    error = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
    if (!error) error = posix_spawnattr_setspecialport_np(&attributes, port, TASK_BOOTSTRAP_PORT);
    if (!error) error = posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    if (!error) error = posix_spawn_file_actions_adddup2(&actions, output_fd, 1);
    if (!error) error = posix_spawn_file_actions_addinherit_np(&actions, 2);
    if (!error) error = posix_spawn(pid, path, &actions, &attributes, argv, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    return error;
}

int ds_launch(const char *path, char *const argv[], int output_fd, uint32_t timeout_ms,
              pid_t *pid, mach_port_t *task) {
    mach_port_t port = MACH_PORT_NULL;
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port) != KERN_SUCCESS) return ENOMEM;
    if (mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND) != KERN_SUCCESS) {
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
        return ENOMEM;
    }
    int error = spawn(path, argv, output_fd, port, pid);
    if (!error) {
        receive_buffer buffer;
        pid_t owner = 0;
        if (receive_port(port, timeout_ms, &buffer) != KERN_SUCCESS) {
            error = ETIMEDOUT;
        } else if (pid_for_task(buffer.message.port.name, &owner) != KERN_SUCCESS || owner != *pid) {
            // Accept nothing but the program launched here.
            mach_msg_destroy(&buffer.message.header);
            error = EPERM;
        } else if (send_port(buffer.message.header.msgh_remote_port, MACH_MSG_TYPE_MOVE_SEND_ONCE, MACH_PORT_NULL,
                             bootstrap_port) != KERN_SUCCESS) {
            mach_port_deallocate(mach_task_self(), buffer.message.port.name);
            error = EPIPE;
        } else {
            *task = buffer.message.port.name;
        }
        if (error) {
            kill(*pid, SIGKILL);
            while (waitpid(*pid, NULL, 0) < 0 && errno == EINTR) {}
        }
    }
    mach_port_deallocate(mach_task_self(), port);
    mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
    return error;
}
