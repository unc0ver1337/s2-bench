// bench logging — survives the process, lands in the app container.
// Documents/bench.log is readable through the Files app when UIFileSharingEnabled
// is on, and always reachable through the container path on disk.
#pragma once

#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>

namespace bench {

inline pthread_mutex_t gLogMutex = PTHREAD_MUTEX_INITIALIZER;

inline void trace(const char* fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);

    pthread_mutex_lock(&gLogMutex);
    const char* home = getenv("HOME");
    if (home && home[0]) {
        char path[512];
        snprintf(path, sizeof(path), "%s/Documents/bench.log", home);
        FILE* file = fopen(path, "a");
        if (file) {
            time_t now = time(nullptr);
            struct tm parts;
            localtime_r(&now, &parts);
            fprintf(file, "%02d:%02d:%02d %s\n",
                    parts.tm_hour, parts.tm_min, parts.tm_sec, line);
            fclose(file);
        }
    }
    fputs("[bench] ", stderr);
    fputs(line, stderr);
    fputc('\n', stderr);
    pthread_mutex_unlock(&gLogMutex);
}

}  // namespace bench
