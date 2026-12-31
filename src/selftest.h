// Scripted input and diagnostic probes used only by the app's self-tests.
// Leaves normal user interaction to window.m, page.m, margin.m, and floating.m.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Runs a named self-test action (`what`) with an optional UTF-8 argument (`arg`).
int32_t nb_probe(const uint8_t *what, size_t n, const uint8_t *arg, size_t m);
