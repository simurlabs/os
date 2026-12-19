/*
 * The clock and the random UUIDs mkfs.btrfs still uses, made the same on
 * every build (ADR 0087): preloaded into mkfs.btrfs only, by
 * iso/root-image.sh.
 *
 * mkfs.btrfs 7.3 makes an image the same every time with SOURCE_DATE_EPOCH
 * and DETERMINISTIC_SEED=1 (file times, the sorted walk, the trees' UUIDs),
 * except for what --subvol creates: each subvolume's UUID comes from
 * libuuid's uuid_generate() and its times from time(). Here those come
 * from SIMURVAN_MKFS_SEED (a counter through splitmix64, every UUID a
 * different one, version 4) and SOURCE_DATE_EPOCH. Either missing stops
 * mkfs.btrfs at once: an image is never made half reproducible.
 *
 * tests/root_image_test.sh builds an image twice, from trees made in
 * different orders at different times, and holds the two to the same
 * SHA-256.
 */
#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static uint64_t state;
static int seeded;

static void stop(const char *why)
{
	fprintf(stderr, "mkfs-seed: %s\n", why);
	_exit(2);
}

static time_t epoch(void)
{
	const char *s = getenv("SOURCE_DATE_EPOCH");
	char *end = NULL;
	unsigned long long v;

	if (!s || !*s)
		stop("SOURCE_DATE_EPOCH is not set");
	v = strtoull(s, &end, 10);
	if (*end || v > (unsigned long long)INT64_MAX)
		stop("SOURCE_DATE_EPOCH is not a number of seconds");
	return (time_t)v;
}

static uint64_t next(void)
{
	uint64_t z;

	if (!seeded) {
		const char *s = getenv("SIMURVAN_MKFS_SEED");
		uint64_t h = 1469598103934665603ULL; /* FNV-1a */

		if (!s || !*s)
			stop("SIMURVAN_MKFS_SEED is not set");
		for (; *s; s++)
			h = (h ^ (unsigned char)*s) * 1099511628211ULL;
		state = h;
		seeded = 1;
	}
	z = (state += 0x9e3779b97f4a7c15ULL);
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
	z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
	return z ^ (z >> 31);
}

void uuid_generate(unsigned char out[16])
{
	uint64_t a = next(), b = next();

	memcpy(out, &a, sizeof(a));
	memcpy(out + 8, &b, sizeof(b));
	out[6] = (unsigned char)((out[6] & 0x0f) | 0x40);
	out[8] = (unsigned char)((out[8] & 0x3f) | 0x80);
}

void uuid_generate_random(unsigned char out[16])
{
	uuid_generate(out);
}

void uuid_generate_time(unsigned char out[16])
{
	uuid_generate(out);
}

int uuid_generate_time_safe(unsigned char out[16])
{
	uuid_generate(out);
	return 0;
}

time_t time(time_t *t)
{
	time_t v = epoch();

	if (t)
		*t = v;
	return v;
}

int gettimeofday(struct timeval *restrict tv, void *restrict tz)
{
	(void)tz;
	tv->tv_sec = epoch();
	tv->tv_usec = 0;
	return 0;
}
