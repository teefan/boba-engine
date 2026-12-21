## Neutral typed field values shared by documents, runtime components, and
## generated adapters.

import std.fmt as fmt
import std.string as string

public enum FieldKind: int
    boolean = 0
    integer = 1
    floating = 2
    text = 3
    enum_ = 4
    reference = 5


public struct FieldValue:
    kind: FieldKind
    bool_value: bool
    int_value: long
    float_value: double
    text_value: string.String


public function field_bool(value: bool) -> FieldValue:
    return FieldValue(
        kind = FieldKind.boolean,
        bool_value = value,
        int_value = 0,
        float_value = 0.0,
        text_value = string.String.create(),
    )


public function field_int(value: long) -> FieldValue:
    return FieldValue(
        kind = FieldKind.integer,
        bool_value = false,
        int_value = value,
        float_value = 0.0,
        text_value = string.String.create(),
    )


public function field_enum(value: long) -> FieldValue:
    return FieldValue(
        kind = FieldKind.enum_,
        bool_value = false,
        int_value = value,
        float_value = 0.0,
        text_value = string.String.create(),
    )


public function field_float(value: double) -> FieldValue:
    return FieldValue(
        kind = FieldKind.floating,
        bool_value = false,
        int_value = 0,
        float_value = value,
        text_value = string.String.create(),
    )


public function field_text(value: str) -> FieldValue:
    return FieldValue(
        kind = FieldKind.text,
        bool_value = false,
        int_value = 0,
        float_value = 0.0,
        text_value = string.String.from_str(value),
    )


public function field_text_owned(value: string.String) -> FieldValue:
    return FieldValue(
        kind = FieldKind.text,
        bool_value = false,
        int_value = 0,
        float_value = 0.0,
        text_value = value,
    )


public function field_reference(value: str) -> FieldValue:
    return FieldValue(
        kind = FieldKind.reference,
        bool_value = false,
        int_value = 0,
        float_value = 0.0,
        text_value = string.String.from_str(value),
    )


public function field_kind_name(kind: FieldKind) -> str:
    match kind:
        FieldKind.boolean:
            return "boolean"
        FieldKind.integer:
            return "integer"
        FieldKind.floating:
            return "float"
        FieldKind.text:
            return "text"
        FieldKind.enum_:
            return "enum"
        FieldKind.reference:
            return "reference"
    return "unknown"


public function field_kind_from_name(name: str) -> Option[FieldKind]:
    if name.equal("boolean"):
        return Option[FieldKind].some(value = FieldKind.boolean)
    if name.equal("integer"):
        return Option[FieldKind].some(value = FieldKind.integer)
    if name.equal("float"):
        return Option[FieldKind].some(value = FieldKind.floating)
    if name.equal("text"):
        return Option[FieldKind].some(value = FieldKind.text)
    if name.equal("enum"):
        return Option[FieldKind].some(value = FieldKind.enum_)
    if name.equal("reference"):
        return Option[FieldKind].some(value = FieldKind.reference)
    return Option[FieldKind].none()


extending FieldValue:
    public function clone() -> FieldValue:
        match this.kind:
            FieldKind.boolean:
                return field_bool(this.bool_value)
            FieldKind.integer:
                return field_int(this.int_value)
            FieldKind.floating:
                return field_float(this.float_value)
            FieldKind.text:
                return field_text(this.text_value.as_str())
            FieldKind.enum_:
                return field_enum(this.int_value)
            FieldKind.reference:
                return field_reference(this.text_value.as_str())
        return field_bool(false)

    public function equals(other: FieldValue) -> bool:
        if this.kind != other.kind:
            return false
        match this.kind:
            FieldKind.boolean:
                return this.bool_value == other.bool_value
            FieldKind.integer:
                return this.int_value == other.int_value
            FieldKind.enum_:
                return this.int_value == other.int_value
            FieldKind.floating:
                return this.float_value == other.float_value
            FieldKind.text:
                return this.text_value.as_str().equal(other.text_value.as_str())
            FieldKind.reference:
                return this.text_value.as_str().equal(other.text_value.as_str())
        return false

    public editable function release() -> void:
        this.text_value.release()

    public function as_display_text() -> string.String:
        match this.kind:
            FieldKind.boolean:
                if this.bool_value:
                    return string.String.from_str("true")
                return string.String.from_str("false")
            FieldKind.integer:
                return fmt.to_string_int(int<-this.int_value)
            FieldKind.enum_:
                return fmt.to_string_int(int<-this.int_value)
            FieldKind.floating:
                var text = string.String.create()
                fmt.append_double_full(ref_of(text), this.float_value)
                return text
            FieldKind.text:
                return string.String.from_str(this.text_value.as_str())
            FieldKind.reference:
                return string.String.from_str(this.text_value.as_str())
        return string.String.create()
