// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

#include "PiHeader.h"
#include "HeaderPort.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

typedef struct {
    ph_report *reports;
    size_t room, first, waiting;
    bool has_gap;
} Ring;

static void put(Ring *ring, ph_report report) {
    if (ring->waiting == ring->room) {
        // The oldest goes, but an end moves to the back: whoever does not hear of it would wait for ever.
        ph_report oldest = ring->reports[ring->first];
        ring->first = (ring->first + 1) % ring->room;
        ring->waiting--;
        if (oldest.has_ended && !report.has_ended) report = oldest;
        ring->has_gap = true;
    }
    ring->reports[(ring->first + ring->waiting++) % ring->room] = report;
}

static size_t get(Ring *ring, ph_report *reports, size_t room) {
    size_t count = 0;
    for (; ring->waiting && count < room; ring->waiting--) {
        reports[count] = ring->reports[ring->first];
        if (ring->has_gap && !reports[count].has_ended) {
            reports[count].event.flags |= PH_EVENT_AFTER_GAP;
            ring->has_gap = false;
        }
        count++;
        ring->first = (ring->first + 1) % ring->room;
    }
    return count;
}

// MARK: The queue of the process

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t news = PTHREAD_COND_INITIALIZER;
static ph_report memory[PH_REPORTS];        // costs none until it is used
static Ring shared = { .reports = memory, .room = PH_REPORTS };

void ph_queue_reports(const HeaderEvent *events, size_t count, void *context) {
    if (ph_is_forked()) return;
    pthread_mutex_lock(&lock);
    for (size_t i = 0; i < count; i++) put(&shared, (ph_report){ .event = events[i], .context = context, .delay_ns = ph_handler_delay() });
    if (!count) put(&shared, (ph_report){ .context = context, .has_ended = true });
    pthread_cond_signal(&news);
    pthread_mutex_unlock(&lock);
}

size_t ph_next_reports(ph_report *reports, size_t room, uint64_t limit_ns) {
    if (!reports || !room || ph_is_forked()) return 0;
    uint64_t begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), passed = 0;
    pthread_mutex_lock(&lock);
    while (!shared.waiting && (limit_ns == UINT64_MAX || (passed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin) < limit_ns)) {
        if (limit_ns == UINT64_MAX) {
            pthread_cond_wait(&news, &lock);
        } else {
            uint64_t left = limit_ns - passed;
            struct timespec time = { (time_t)(left / 1000000000), (long)(left % 1000000000) };
            pthread_cond_timedwait_relative_np(&news, &lock, &time);
        }
    }
    size_t count = get(&shared, reports, room);
    pthread_mutex_unlock(&lock);
    return count;
}

// MARK: Queues of one's own

struct ph_queue {
    pthread_mutex_t lock;
    Ring ring;
    int pipe[2];                // has one byte in it while reports wait
    uint32_t levels, heard;     // heard: pins of which something came since their watch began
    uint8_t edges[kHeaderPins];
    uint32_t number, pin_numbers[kHeaderPins];
    ph_report reports[];
};

int ph_queue_open(size_t room, ph_queue **queue) {
    if (!room || room > PH_REPORTS || !queue) return PH_BAD_ARGUMENT;
    if (ph_is_forked()) return PH_FORKED;
    ph_queue *new = calloc(1, sizeof(ph_queue) + room * sizeof(ph_report));
    if (!new || pipe(new->pipe)) {
        int reason = errno;
        free(new);
        errno = reason;
        return PH_FAILED;
    }
    for (int i = 0; i < 2; i++) {
        fcntl(new->pipe[i], F_SETFD, FD_CLOEXEC);
        fcntl(new->pipe[i], F_SETFL, O_NONBLOCK);
    }
    pthread_mutex_init(&new->lock, NULL);
    new->ring = (Ring){ .reports = new->reports, .room = room };
    *queue = new;
    return PH_OK;
}

void ph_queue_close(ph_queue *queue) {
    if (!queue) return;
    // The edge thread may still have something for it, also when the driver has ended and nothing is watched any more.
    ph_forget_context(queue);
    close(queue->pipe[0]);
    close(queue->pipe[1]);
    // In a copy made by fork() a thread that is not there may have the lock for good.
    if (!ph_is_forked()) pthread_mutex_destroy(&queue->lock);
    free(queue);
}

// With its lock held
static void add(ph_queue *queue, ph_report report) {
    if (!queue->ring.waiting) (void)!write(queue->pipe[1], "", 1);
    put(&queue->ring, report);
}

static void add_edge(ph_queue *queue, const HeaderEvent *event, int level) {
    if (!(queue->edges[event->pin] & (level ? kGPIOEdgesRising : kGPIOEdgesFalling))) return;
    ph_report report = { .event = *event, .context = queue, .delay_ns = ph_handler_delay(), .number = ++queue->number, .pin_number = ++queue->pin_numbers[event->pin] };
    report.event.level = (uint8_t)level;
    add(queue, report);
}

static void to_queue(const HeaderEvent *events, size_t count, void *context) {
    ph_queue *queue = context;
    if (ph_is_forked()) return;
    pthread_mutex_lock(&queue->lock);
    for (size_t i = 0; i < count; i++) {
        const HeaderEvent *event = &events[i];
        uint32_t bit = 1u << event->pin;
        int level = event->level != 0, before = queue->levels >> event->pin & 1;
        if (event->flags & PH_EVENT_AFTER_GAP) {        // nobody knows how many, but the numbers show it
            queue->number++;
            queue->pin_numbers[event->pin]++;
        }
        if (event->flags & kEventMerged) {              // there and back, or once more than that
            if (level != before) add_edge(queue, event, level);
            add_edge(queue, event, !level);
        }
        add_edge(queue, event, level);
        queue->levels = level ? queue->levels | bit : queue->levels & ~bit;
        queue->heard |= bit;
    }
    if (!count) add(queue, (ph_report){ .context = queue, .has_ended = true });
    pthread_mutex_unlock(&queue->lock);
}

bool ph_is_queue(ph_edge_handler handler) { return handler == to_queue; }

int ph_queue_watch(ph_queue *queue, uint32_t pins, int edges, uint64_t debounce_ns) {
    if (!queue || !pins || pins >> kHeaderPins || edges < (debounce_ns ? 0 : kGPIOEdgesRising) || edges > kGPIOEdgesBoth || debounce_ns > 3600ull * 1000000000) return PH_BAD_ARGUMENT;
    // Nothing of an older watch may come in between.
    int error = ph_unwatch(pins);
    uint32_t levels = 0;
    if (!error) error = ph_read(&levels);
    if (error) return error;
    pthread_mutex_lock(&queue->lock);
    queue->levels = (queue->levels & ~pins) | (levels & pins);
    queue->heard &= ~pins;
    for (int pin = 0; pin < kHeaderPins; pin++) if (pins >> pin & 1) queue->edges[pin] = (uint8_t)edges;
    pthread_mutex_unlock(&queue->lock);
    error = ph_watch(pins, debounce_ns ? kGPIOEdgesBoth : edges, debounce_ns, PH_REPORT_STEADY, to_queue, queue);
    if (error) return error;
    // Before the watch began the level may have changed, and that is no edge. The watch and the queue have to begin with the same one, also if it is not steady.
    levels = ph_watch_levels(pins);
    pthread_mutex_lock(&queue->lock);
    pins &= ~queue->heard;
    queue->levels = (queue->levels & ~pins) | (levels & pins);
    pthread_mutex_unlock(&queue->lock);
    return PH_OK;
}

uint32_t ph_queue_levels(ph_queue *queue) {
    if (!queue || ph_is_forked()) return 0;
    pthread_mutex_lock(&queue->lock);
    uint32_t levels = queue->levels;
    pthread_mutex_unlock(&queue->lock);
    return levels;
}

size_t ph_queue_next(ph_queue *queue, ph_report *reports, size_t room) {
    if (!queue || !reports || !room || ph_is_forked()) return 0;
    pthread_mutex_lock(&queue->lock);
    size_t count = get(&queue->ring, reports, room);
    char byte;
    if (count && !queue->ring.waiting) (void)!read(queue->pipe[0], &byte, 1);
    pthread_mutex_unlock(&queue->lock);
    return count;
}

void ph_queue_wake(ph_queue *queue) { if (queue) to_queue(NULL, 0, queue); }

int ph_queue_descriptor(const ph_queue *queue) { return queue ? queue->pipe[0] : -1; }
