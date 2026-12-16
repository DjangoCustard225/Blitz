#pragma once
// Autosign: run independent work items on every core.
#include <algorithm>
#include <atomic>
#include <thread>
#include <vector>
#ifdef __APPLE__
#include <pthread/qos.h>
#endif

/// Calls fn(i) for i in [0, n) on up to `limit` threads (0 = one per core), handing out
/// items one at a time so uneven items balance. Stops early and returns false once any
/// call returns false.
template <typename Fn>
static bool ParallelFor(size_t n, Fn fn, size_t limit = 0)
{
	std::atomic<size_t> next(0);
	std::atomic<bool> ok(true);
	size_t cores = std::max(1u, std::thread::hardware_concurrency());
	size_t threads = std::min(n, limit ? std::min(limit, cores) : cores);
	auto work = [&]() {
		for (size_t i; ok && (i = next++) < n;) {
			if (!fn(i)) ok = false;
		}
	};
	if (threads <= 1) {
		work();
		return ok;
	}
	std::vector<std::thread> pool;
	pool.reserve(threads - 1);
	for (size_t t = 1; t < threads; t++) {
		pool.emplace_back([&]() {
#ifdef __APPLE__
			// New threads start at the default QoS, which iOS may keep on efficiency cores.
			pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
#endif
			work();
		});
	}
	work();
	for (auto& th : pool) th.join();
	return ok;
}
