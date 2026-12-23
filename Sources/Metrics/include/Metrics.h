#include <stdint.h>
#include <stdbool.h>
typedef struct { uint32_t user, system, nice, idle; } Ticks;
bool read_ticks(Ticks *out);
double read_memory(void);
double read_swap(void);
double read_gpu(void);
typedef void (*task_callback)(const char *, int, uint64_t, uint64_t, uint64_t, void *);
void read_tasks(bool detailed, task_callback callback, void *context);
bool task_identity(int pid, uint64_t *start);
double task_started_at(int pid, uint64_t expected);
