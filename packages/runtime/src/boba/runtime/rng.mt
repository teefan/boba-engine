## Deterministic RNG wrapper with an explicit algorithm version for replay.

import std.random as random

public const RNG_ALGORITHM: str = "pcg32-v1"


public struct DeterministicRng:
    inner: random.Rng
    seed: ulong


public function rng_from_seed(seed: ulong) -> DeterministicRng:
    return DeterministicRng(inner = random.from_seed(seed), seed = seed)


extending DeterministicRng:
    public editable function next_uint() -> uint:
        return this.inner.next_uint()

    public editable function next_ulong() -> ulong:
        return this.inner.next_ulong()

    public editable function next_uint_range(minimum: uint, maximum: uint) -> uint:
        if minimum >= maximum:
            return minimum
        let range = maximum - minimum
        let raw = this.inner.next_uint()
        return minimum + (raw % range)

    public function state() -> ulong:
        return this.inner.state

    public function increment() -> ulong:
        return this.inner.increment

    public editable function restore(state_value: ulong, increment_value: ulong) -> void:
        this.inner.state = state_value
        this.inner.increment = increment_value

    public function algorithm_version() -> str:
        return RNG_ALGORITHM
