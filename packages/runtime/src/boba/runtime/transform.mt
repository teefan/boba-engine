## Optional 2D transforms: local TRS, affine composition, inverse/decompose.

import std.math as math

const EPSILON: double = 0.000001


public struct Transform2D:
    x: double
    y: double
    rotation: double
    scale_x: double
    scale_y: double


public struct Affine2D:
    a: double
    b: double
    c: double
    d: double
    tx: double
    ty: double


public function transform_identity() -> Transform2D:
    return Transform2D(x = 0.0, y = 0.0, rotation = 0.0, scale_x = 1.0, scale_y = 1.0)


public function affine_identity() -> Affine2D:
    return Affine2D(a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0)


public function transform_to_affine(local: Transform2D) -> Affine2D:
    let cosine = math.cos(local.rotation)
    let sine = math.sin(local.rotation)
    return Affine2D(
        a = cosine * local.scale_x,
        b = sine * local.scale_x,
        c = -sine * local.scale_y,
        d = cosine * local.scale_y,
        tx = local.x,
        ty = local.y,
    )


public function affine_compose(parent: Affine2D, child: Affine2D) -> Affine2D:
    return Affine2D(
        a = parent.a * child.a + parent.c * child.b,
        b = parent.b * child.a + parent.d * child.b,
        c = parent.a * child.c + parent.c * child.d,
        d = parent.b * child.c + parent.d * child.d,
        tx = parent.a * child.tx + parent.c * child.ty + parent.tx,
        ty = parent.b * child.tx + parent.d * child.ty + parent.ty,
    )


public function affine_determinant(value: Affine2D) -> double:
    return value.a * value.d - value.b * value.c


public function affine_inverse(value: Affine2D) -> Option[Affine2D]:
    let det = affine_determinant(value)
    if math.abs(det) < EPSILON:
        return Option[Affine2D].none()
    let inv_det = 1.0 / det
    let ia = value.d * inv_det
    let ib = -value.b * inv_det
    let ic = -value.c * inv_det
    let id = value.a * inv_det
    let itx = -(ia * value.tx + ic * value.ty)
    let ity = -(ib * value.tx + id * value.ty)
    return Option[Affine2D].some(value = Affine2D(a = ia, b = ib, c = ic, d = id, tx = itx, ty = ity))


public function affine_decompose(value: Affine2D) -> Option[Transform2D]:
    let sx = math.sqrt(value.a * value.a + value.b * value.b)
    if sx < EPSILON:
        return Option[Transform2D].none()
    let det = affine_determinant(value)
    let sy = det / sx
    if math.abs(sy) < EPSILON:
        return Option[Transform2D].none()
    let rotation = math.atan2(value.b, value.a)
    let cosine = math.cos(rotation)
    let sine = math.sin(rotation)
    let expected_c = -sine * sy
    let expected_d = cosine * sy
    if math.abs(value.c - expected_c) > 0.0001 or math.abs(value.d - expected_d) > 0.0001:
        return Option[Transform2D].none()
    return Option[Transform2D].some(value = Transform2D(
        x = value.tx,
        y = value.ty,
        rotation = rotation,
        scale_x = sx,
        scale_y = sy,
    ))


public function affine_transform_point(value: Affine2D, x: double, y: double) -> array[double, 2]:
    return array[double, 2](
        value.a * x + value.c * y + value.tx,
        value.b * x + value.d * y + value.ty,
    )


public function transform_approx_equal(left: Transform2D, right: Transform2D) -> bool:
    return (
        math.abs(left.x - right.x) < 0.0001
        and math.abs(left.y - right.y) < 0.0001
        and math.abs(left.rotation - right.rotation) < 0.0001
        and math.abs(left.scale_x - right.scale_x) < 0.0001
        and math.abs(left.scale_y - right.scale_y) < 0.0001
    )
