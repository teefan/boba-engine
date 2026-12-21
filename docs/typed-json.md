# Typed JSON transfer codec (Milestone 4)

Boba now has a staged typed serialization proof for one real data-transfer
type, `boba.runtime.resource.ResolvedResource`, built on Milk Tea's
`std.json.codec` reflection API (`MTLang/docs/typed-json.md`).  The staged file
is `packages/runtime/candidate/boba/runtime/typed_transfer.mt`; it is not part
of the released 0.41.0 compatibility path until a compatible compiler release
ships `std.json.codec`.

## What the staged codec covers

`resolved_resource_codec()` builds a `Codec[ResolvedResource]` from explicit
field specs and reusable codecs:

- `ResolvedResource` fields: `id`, `type_id`, `has_base`, `base_id` and
  `fields: Vec[ResolvedResourceField]`.
- `ResolvedResourceField` fields: `id`, `type_id`, `value` and
  `layers: Vec[ResourceProvenanceLayer]`.
- `ResourceProvenanceLayer` fields: `kind`, `owner_resource`, `field_id`,
  `value`, `explicit`, `masked` and `writable`.
- `value_mod.FieldValue` uses a Boba-owned custom codec preserving Boba's
  existing field-value wire shape: JSON boolean, integer, floating number,
  string, or `{"$asset": "..."}` for references (and integer for enum fields).
  `FieldKind` names/validation remain Boba semantics; the shared layer only
  provides the typed codec plumbing.

The builder releases its temporary codecs and field-spec vectors; the returned
codec retains the inner references it needs.  Callers release it with
`codec.release()`.  Decoded values own fresh strings/vectors independent of the
parsed JSON input; release them recursively with
`codec.release_value(ref_of(value))`.

Boba's gameplay save formats, version markers, migrations, journal/recovery
policy and resource semantics remain in Boba and were not moved into the
shared serialization layer.

## Neutral fixture and Boba fixture

- Milk Tea neutral fixture: `MTLang/test/mt/json_codec_test.mt` covers nested
  structs, owned strings, options, vectors, policies (rename, unknown, missing,
  defaults, skipped fields), enum widths/negatives, tagged variants, custom
  codecs, range checks, paths, input-release ownership and partial-failure
  cleanup under ASan/LSan.  See `MTLang/docs/typed-json.md`.
- Boba data-transfer fixture: `tools/typed_json_transfer_test.mt` exercises
  `ResolvedResource` round-trip/re-encode byte equality, input-release ownership,
  all six `FieldValue` kinds, nested error paths
  (`$.fields[0].layers[0].value` etc.), partial decode cleanup, and Boba wire
  shape errors.  It is run by `tools/typed_json_migration_test.py` in a
  temporary workspace with the candidate module overlaid at
  `packages/runtime/src/boba/runtime/typed_transfer.mt`.

## Commands and local evidence

```sh
cd ../BobaEngine
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/typed_json_migration_test.py
```

Local result (evidence `tmp/typed_json_migration_evidence.json`): candidate
`0.41.0` binary SHA-256
`dc72a36cd63d2105750c723659bad2e25c16831b3d1731ff20438fa021cc2da3`, candidate
commit recorded at run time, resolved std root `MTLang/std`:

- `boba.runtime.typed_transfer` checks clean;
- `tools/typed_json_transfer_test.mt` passes 3/3 cases normally and 3/3 under
  `--sanitize` (ASan/LSan/UBSan), with no leaks in the partial-failure cases;
- the normal pinned checkout is unchanged and remains compatible with released
  0.41.0 (no candidate module is imported by default modules).

The pinned `env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh` gate is run
independently; this candidate path never modifies `toolchain.env`.  Hosted CI
was not run.
