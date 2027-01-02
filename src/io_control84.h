#pragma once
#include "live.h"
static inline bool io85_on(const char *key)
{
	const char *v = getenv(key);
	return v && !strcmp(v, "1");
}

/* GetSystemTimes counts idle time in kernel time. */
static int capture83_cpu(u64 *last_total, u64 *last_idle)
{
	FILETIME idle, kernel, user;
	ULARGE_INTEGER i, k, u;
	if (!GetSystemTimes(&idle, &kernel, &user))
		return -1;
	memcpy(&i, &idle, sizeof(i));
	memcpy(&k, &kernel, sizeof(k));
	memcpy(&u, &user, sizeof(u));
	u64 total = k.QuadPart + u.QuadPart;
	u64 interval = total - *last_total, rest = i.QuadPart - *last_idle;
	*last_total = total;
	*last_idle = i.QuadPart;
	return interval && rest <= interval ? (int)(100 * (interval - rest) / interval) : -1;
}

