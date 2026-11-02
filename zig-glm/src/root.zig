const std = @import("std");

const GraphicsApi = enum {
    Vulkan,
    OpenGL,
};

pub fn as(comptime Real: type, comptime api: GraphicsApi) type {
    const type_info = @typeInfo(Real);

    if (type_info != .float and type_info != .int) {
        @compileError(@typeName(Real) ++ " has to be an interger or floating point type, got a " ++ @tagName(type_info));
    }

    return struct {
        fn SwizzleTypeByElements(comptime i: u3) type {
            return switch (i) {
                1 => Real,
                2 => Vec2,
                3 => Vec3,
                4 => Vec4,
                else => @compileError("Swizzle can take up to 4 elements"),
            };
        }

        fn VectorMixin(comptime Self: type) type {
            const self_type_info = @typeInfo(Self);

            if (self_type_info != .@"struct") {
                @compileError(@typeName(Self) ++ " has to be a struct, got a " ++ @tagName(self_type_info));
            }

            const vec_type = self_type_info.@"struct";

            if (!@hasDecl(Self, "toVector") or !@hasDecl(Self, "fromVector")) {
                @compileError(@typeName(Self) ++ " has to have conversion functions from and to @Vector.");
            }

            return struct {
                fn all(value: Real) Self {
                    @setFloatMode(.optimized);

                    return Self.fromVector(@splat(value));
                }

                fn abs(a: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(@abs(a.toVector()));
                }

                fn add(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(a.toVector() + b.toVector());
                }

                fn sub(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(a.toVector() - b.toVector());
                }

                fn mul(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(a.toVector() * b.toVector());
                }

                fn div(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(a.toVector() / b.toVector());
                }

                fn mod(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(a.toVector() % b.toVector());
                }

                fn binAnd(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .int) {
                        @compileError("To call binAnd() " ++ @typeName(Real) ++ " has to be an interger type, got a " ++ @tagName(type_info));
                    }

                    return Self.fromVector(a.toVector() & b.toVector());
                }

                fn binOr(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .int) {
                        @compileError("To call binOr() " ++ @typeName(Real) ++ " has to be an interger type, got a " ++ @tagName(type_info));
                    }

                    return Self.fromVector(a.toVector() | b.toVector());
                }

                fn binXor(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .int) {
                        @compileError("To call binXor() " ++ @typeName(Real) ++ " has to be an interger type, got a " ++ @tagName(type_info));
                    }

                    return Self.fromVector(a.toVector() ^ b.toVector());
                }

                fn binShl(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .int) {
                        @compileError("To call binShl() " ++ @typeName(Real) ++ " has to be an interger type, got a " ++ @tagName(type_info));
                    }

                    const ShiftInt = @Int(.unsigned, std.math.log2(type_info.int.bits));

                    const b_vec = b.toVector();
                    const vec_len = @typeInfo(@TypeOf(b_vec)).vector.len;

                    const shift_vec: @Vector(vec_len, ShiftInt) = @intCast(b_vec);

                    return Self.fromVector(a.toVector() << shift_vec);
                }

                fn binShr(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .int) {
                        @compileError("To call binShr() " ++ @typeName(Real) ++ " has to be an interger type, got a " ++ @tagName(type_info));
                    }

                    const ShiftInt = @Int(.unsigned, std.math.log2(type_info.int.bits));

                    const b_vec = b.toVector();
                    const vec_len = @typeInfo(@TypeOf(b_vec)).vector.len;

                    const shift_vec: @Vector(vec_len, ShiftInt) = @intCast(b_vec);

                    return Self.fromVector(a.toVector() >> shift_vec);
                }

                fn neg(a: Self) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .float and type_info != .int) {
                        @compileError("To call neg() " ++ @typeName(Real) ++ " has to be an signed interger or floating point type, got a " ++ @tagName(type_info));
                    }
                    if (type_info == .int and type_info.int.signedness != .signed) {
                        @compileError("To call neg() " ++ @typeName(Real) ++ " has to be an signed interger type, got a unsigned " ++ @tagName(type_info));
                    }

                    return Self.fromVector(-a.toVector());
                }

                fn dot(a: Self, b: Self) Real {
                    @setFloatMode(.optimized);
                    return @reduce(.Add, a.mul(b).toVector());
                }

                const scale = mulScalar;

                fn length(a: Self) Real {
                    @setFloatMode(.optimized);
                    return @sqrt(a.length2());
                }

                fn length2(a: Self) Real {
                    @setFloatMode(.optimized);
                    return a.dot(a);
                }

                fn distance(a: Self, b: Self) Real {
                    @setFloatMode(.optimized);
                    return @sqrt(a.distance2(b));
                }

                fn distance2(a: Self, b: Self) Real {
                    @setFloatMode(.optimized);
                    return a.sub(b).length2();
                }

                fn normalize(vec: Self) Self {
                    @setFloatMode(.optimized);
                    const len = vec.length();
                    return if (len != 0)
                        vec.scale(1 / len)
                    else
                        Self.zero;
                }

                fn componentMin(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(@min(a.toVector(), b.toVector()));
                }

                fn componentMax(a: Self, b: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(@max(a.toVector(), b.toVector()));
                }

                fn componentClamp(a: Self, min: Self, max: Self) Self {
                    @setFloatMode(.optimized);
                    return Self.fromVector(std.math.clamp(a.toVector(), min.toVector(), max.toVector()));
                }

                fn lerp(a: Self, b: Self, f: Real) Self {
                    @setFloatMode(.optimized);
                    if (type_info != .float) {
                        @compileError(@typeName(Real) ++ " has to be a floating point type, got a " ++ @tagName(type_info));
                    }

                    return a.add(b.sub(a).scale(f));
                }

                fn eql(a: Self, b: Self) bool {
                    @setFloatMode(.optimized);
                    return @reduce(.And, a.toVector() == b.toVector());
                }

                fn approxEqAbs(a: Self, b: Self, tolerance: Real) bool {
                    @setFloatMode(.optimized);
                    if (type_info != .float) {
                        @compileError(@typeName(Real) ++ " has to be a floating point type, got a " ++ @tagName(type_info));
                    }

                    inline for (vec_type.fields) |fld| {
                        if (!std.math.approxEqAbs(Real, @field(a, fld.name), @field(b, fld.name), tolerance))
                            return false;
                    }
                    return true;
                }

                fn approxEqRel(a: Self, b: Self, tolerance: Real) bool {
                    @setFloatMode(.optimized);
                    if (type_info != .float) {
                        @compileError(@typeName(Real) ++ " has to be a floating point type, got a " ++ @tagName(type_info));
                    }

                    inline for (vec_type.fields) |fld| {
                        if (!std.math.approxEqRel(Real, @field(a, fld.name), @field(b, fld.name), tolerance))
                            return false;
                    }
                    return true;
                }

                fn swizzle(self: Self, comptime components: []const u8) SwizzleTypeByElements(components.len) {
                    @setFloatMode(.optimized);
                    const T = SwizzleTypeByElements(components.len);
                    var result: T = undefined;

                    if (components.len > 1) {
                        inline for (0..components.len) |i| {
                            const slice = components[i .. i + 1];
                            const temp = if (comptime std.mem.eql(u8, slice, "0"))
                                0
                            else if (comptime std.mem.eql(u8, slice, "1"))
                                1
                            else
                                @field(self, slice);
                            @field(result, switch (i) {
                                0 => "x",
                                1 => "y",
                                2 => "z",
                                3 => "w",
                                else => @compileError("index out of bounds"),
                            }) = temp;
                        }
                    } else if (components.len == 1) {
                        result = @field(self, components);
                    }

                    return result;
                }

                fn addScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return add(a, Self.all(b));
                }

                fn subScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return sub(a, Self.all(b));
                }

                fn mulScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return mul(a, Self.all(b));
                }

                fn divScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return div(a, Self.all(b));
                }

                fn modScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return mod(a, Self.all(b));
                }

                fn binAndScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return binAnd(a, Self.all(b));
                }

                fn binOrScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return binOr(a, Self.all(b));
                }

                fn binXorScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return binXor(a, Self.all(b));
                }

                fn binShlScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return binShl(a, Self.all(b));
                }

                fn binShrScalar(a: Self, b: Real) Self {
                    @setFloatMode(.optimized);
                    return binShr(a, Self.all(b));
                }
            };
        }

        pub const Vec2 = extern struct {
            const Self = @This();
            const Vector = @Vector(2, Real);

            x: Real,
            y: Real,

            pub const zero = Self.all(0);
            pub const one = Self.all(1);
            pub const unitX = Self.new(1, 0);
            pub const unitY = Self.new(0, 1);

            pub fn new(x: Real, y: Real) Self {
                @setFloatMode(.optimized);
                return Self{ .x = x, .y = y };
            }

            pub fn format(self: Self, writer: *std.Io.Writer) !void {
                @setFloatMode(.optimized);
                try writer.print("vec2({d:.2}, {d:.2})", .{ self.x, self.y });
            }

            fn getField(self: Self, comptime index: comptime_int) Real {
                @setFloatMode(.optimized);
                switch (index) {
                    0 => return self.x,
                    1 => return self.y,
                    else => @compileError("index out of bounds"),
                }
            }

            fn setField(self: *Self, comptime index: comptime_int, val: Real) void {
                @setFloatMode(.optimized);
                switch (index) {
                    0 => self.x = val,
                    1 => self.y = val,
                    else => @compileError("index out of bounds"),
                }
            }

            pub fn transform(self: Self, mat: Mat2) Self {
                @setFloatMode(.optimized);
                var result = zero;

                inline for (0..2) |i| {
                    result.x += self.getField(i) * mat.fields[i][0];
                    result.y += self.getField(i) * mat.fields[i][1];
                }

                return result;
            }

            pub fn rotate(self: Self, angle: Real) Self {
                @setFloatMode(.optimized);
                if (type_info != .float) {
                    @compileError(@typeName(Real) ++ " has to be a floating point type, got a " ++ @tagName(type_info));
                }

                const sin = @sin(angle);
                const cos = @cos(angle);

                return self.rotateSinCos(sin, cos);
            }

            pub fn rotateSinCos(self: Self, sin: Real, cos: Real) Self {
                @setFloatMode(.optimized);
                if (type_info != .float) {
                    @compileError(@typeName(Real) ++ " has to be a floating point type, got a " ++ @tagName(type_info));
                }

                return Self{
                    .x = self.x * cos - self.y * sin,
                    .y = self.x * sin + self.y * cos,
                };
            }

            pub fn toVector(self: Self) Vector {
                @setFloatMode(.optimized);
                return Vector{ self.x, self.y };
            }

            pub fn fromVector(vec: Vector) Self {
                @setFloatMode(.optimized);
                return Self{ .x = vec[0], .y = vec[1] };
            }

            const mixin = VectorMixin(Self);
            pub const all = mixin.all;
            pub const abs = mixin.abs;
            pub const add = mixin.add;
            pub const sub = mixin.sub;
            pub const mul = mixin.mul;
            pub const div = mixin.div;
            pub const mod = mixin.mod;
            pub const binAnd = mixin.binAnd;
            pub const binOr = mixin.binOr;
            pub const binXor = mixin.binXor;
            pub const binShl = mixin.binShl;
            pub const binShr = mixin.binShr;
            pub const neg = mixin.neg;
            pub const dot = mixin.dot;
            pub const scale = mixin.scale;
            pub const length = mixin.length;
            pub const length2 = mixin.length2;
            pub const distance = mixin.distance;
            pub const distance2 = mixin.distance2;
            pub const normalize = mixin.normalize;
            pub const componentMin = mixin.componentMin;
            pub const componentMax = mixin.componentMax;
            pub const componentClamp = mixin.componentClamp;
            pub const lerp = mixin.lerp;
            pub const eql = mixin.eql;
            pub const approxEqAbs = mixin.approxEqAbs;
            pub const approxEqRel = mixin.approxEqRel;
            pub const swizzle = mixin.swizzle;

            pub const addScalar = mixin.addScalar;
            pub const subScalar = mixin.subScalar;
            pub const mulScalar = mixin.mulScalar;
            pub const divScalar = mixin.divScalar;
            pub const modScalar = mixin.modScalar;
            pub const binAndScalar = mixin.binAndScalar;
            pub const binOrScalar = mixin.binOrScalar;
            pub const binXorScalar = mixin.binXorScalar;
            pub const binShlScalar = mixin.binShlScalar;
            pub const binShrScalar = mixin.binShrScalar;
        };

        pub const Vec3 = extern struct {
            const Self = @This();
            const Vector = @Vector(3, Real);

            x: Real,
            y: Real,
            z: Real,

            pub const zero = Self.all(0);
            pub const one = Self.all(1);
            pub const unitX = Self.new(1, 0, 0);
            pub const unitY = Self.new(0, 1, 0);
            pub const unitZ = Self.new(0, 0, 1);

            pub fn new(x: Real, y: Real, z: Real) Self {
                @setFloatMode(.optimized);
                return Self{ .x = x, .y = y, .z = z };
            }

            pub fn format(self: Self, writer: *std.Io.Writer) !void {
                @setFloatMode(.optimized);
                try writer.print("vec3({d:.2}, {d:.2}, {d:.2})", .{ self.x, self.y, self.z });
            }

            fn getField(self: Self, comptime index: comptime_int) Real {
                @setFloatMode(.optimized);
                switch (index) {
                    0 => return self.x,
                    1 => return self.y,
                    2 => return self.z,
                    else => @compileError("index out of bounds"),
                }
            }

            fn setField(self: *Self, comptime index: comptime_int, val: Real) void {
                @setFloatMode(.optimized);
                switch (index) {
                    0 => self.x = val,
                    1 => self.y = val,
                    2 => self.z = val,
                    else => @compileError("index out of bounds"),
                }
            }

            pub fn cross(a: Self, b: Self) Self {
                @setFloatMode(.optimized);
                return Self{
                    .x = a.y * b.z - a.z * b.y,
                    .y = a.z * b.x - a.x * b.z,
                    .z = a.x * b.y - a.y * b.x,
                };
            }

            pub fn toAffinePosition(self: Self) Vec4 {
                @setFloatMode(.optimized);
                return swizzle(self, &.{ "x", "y", "z", "1" });
            }

            pub fn toAffineDirection(self: Self) Vec4 {
                @setFloatMode(.optimized);
                return swizzle(self, &.{ "x", "y", "z", "0" });
            }

            pub fn fromAffinePosition(a: Vec4) Self {
                @setFloatMode(.optimized);
                return Self{
                    .x = a.x / a.w,
                    .y = a.y / a.w,
                    .z = a.z / a.w,
                };
            }

            pub fn fromAffineDirection(a: Vec4) Self {
                @setFloatMode(.optimized);
                return a.swizzle(&.{ "x", "y", "z" });
            }

            pub fn transform(self: Self, mat: Mat3) Self {
                @setFloatMode(.optimized);
                var result = zero;

                inline for (0..3) |i| {
                    result.x += self.getField(i) * mat.fields[i][0];
                    result.y += self.getField(i) * mat.fields[i][1];
                    result.z += self.getField(i) * mat.fields[i][2];
                }

                return result;
            }

            pub fn transformPosition(self: Self, mat: Mat4) Self {
                @setFloatMode(.optimized);
                return fromAffinePosition(self.toAffinePosition().transform(mat));
            }

            pub fn transformDirection(self: Self, mat: Mat4) Self {
                @setFloatMode(.optimized);
                return fromAffineDirection(self.toAffineDirection().transform(mat));
            }

            pub fn toVector(self: Self) Vector {
                @setFloatMode(.optimized);
                return Vector{ self.x, self.y, self.z };
            }

            pub fn fromVector(vec: Vector) Self {
                @setFloatMode(.optimized);
                return Self{ .x = vec[0], .y = vec[1], .z = vec[2] };
            }

            const mixin = VectorMixin(Self);
            pub const all = mixin.all;
            pub const abs = mixin.abs;
            pub const add = mixin.add;
            pub const sub = mixin.sub;
            pub const mul = mixin.mul;
            pub const div = mixin.div;
            pub const mod = mixin.mod;
            pub const binAnd = mixin.binAnd;
            pub const binOr = mixin.binOr;
            pub const binXor = mixin.binXor;
            pub const binShl = mixin.binShl;
            pub const binShr = mixin.binShr;
            pub const neg = mixin.neg;
            pub const dot = mixin.dot;
            pub const scale = mixin.scale;
            pub const length = mixin.length;
            pub const length2 = mixin.length2;
            pub const distance = mixin.distance;
            pub const distance2 = mixin.distance2;
            pub const normalize = mixin.normalize;
            pub const componentMin = mixin.componentMin;
            pub const componentMax = mixin.componentMax;
            pub const componentClamp = mixin.componentClamp;
            pub const lerp = mixin.lerp;
            pub const eql = mixin.eql;
            pub const approxEqAbs = mixin.approxEqAbs;
            pub const approxEqRel = mixin.approxEqRel;
            pub const swizzle = mixin.swizzle;

            pub const addScalar = mixin.addScalar;
            pub const subScalar = mixin.subScalar;
            pub const mulScalar = mixin.mulScalar;
            pub const divScalar = mixin.divScalar;
            pub const modScalar = mixin.modScalar;
            pub const binAndScalar = mixin.binAndScalar;
            pub const binOrScalar = mixin.binOrScalar;
            pub const binXorScalar = mixin.binXorScalar;
            pub const binShlScalar = mixin.binShlScalar;
            pub const binShrScalar = mixin.binShrScalar;
        };

        pub const Vec4 = extern struct {
            const Self = @This();
            const Vector = @Vector(4, Real);

            x: Real,
            y: Real,
            z: Real,
            w: Real,

            pub const zero = Self.all(0);
            pub const one = Self.all(1);
            pub const unitX = Self.new(1, 0, 0, 0);
            pub const unitY = Self.new(0, 1, 0, 0);
            pub const unitZ = Self.new(0, 0, 1, 0);
            pub const unitW = Self.new(0, 0, 0, 1);

            pub fn new(x: Real, y: Real, z: Real, w: Real) Self {
                @setFloatMode(.optimized);
                return Self{ .x = x, .y = y, .z = z, .w = w };
            }

            pub fn format(self: Self, writer: *std.Io.Writer) !void {
                @setFloatMode(.optimized);
                try writer.print("vec4({d:.2}, {d:.2}, {d:.2}, {d:.2})", .{ self.x, self.y, self.z, self.w });
            }

            fn getField(self: Self, comptime index: comptime_int) Real {
                @setFloatMode(.optimized);
                switch (index) {
                    0 => return self.x,
                    1 => return self.y,
                    2 => return self.z,
                    3 => return self.w,
                    else => @compileError("index out of bounds"),
                }
            }

            fn setField(self: *Self, comptime index: comptime_int, val: Real) void {
                @setFloatMode(.optimized);
                switch (index) {
                    0 => self.x = val,
                    1 => self.y = val,
                    2 => self.z = val,
                    3 => self.w = val,
                    else => @compileError("index out of bounds"),
                }
            }

            pub fn transform(self: Self, mat: Mat4) Self {
                @setFloatMode(.optimized);
                const vec_x = all(self.x).toVector() * mat.fields[0];
                const vec_y = all(self.y).toVector() * mat.fields[1];
                const vec_z = all(self.z).toVector() * mat.fields[2];
                const vec_w = all(self.w).toVector() * mat.fields[3];

                return fromVector(vec_x + vec_y + vec_z + vec_w);
            }

            pub fn toVector(self: Self) Vector {
                @setFloatMode(.optimized);
                return Vector{ self.x, self.y, self.z, self.w };
            }

            pub fn fromVector(vec: Vector) Self {
                @setFloatMode(.optimized);
                return Self{ .x = vec[0], .y = vec[1], .z = vec[2], .w = vec[3] };
            }

            const mixin = VectorMixin(Self);
            pub const all = mixin.all;
            pub const abs = mixin.abs;
            pub const add = mixin.add;
            pub const sub = mixin.sub;
            pub const mul = mixin.mul;
            pub const div = mixin.div;
            pub const mod = mixin.mod;
            pub const binAnd = mixin.binAnd;
            pub const binOr = mixin.binOr;
            pub const binXor = mixin.binXor;
            pub const binShl = mixin.binShl;
            pub const binShr = mixin.binShr;
            pub const neg = mixin.neg;
            pub const dot = mixin.dot;
            pub const scale = mixin.scale;
            pub const length = mixin.length;
            pub const length2 = mixin.length2;
            pub const distance = mixin.distance;
            pub const distance2 = mixin.distance2;
            pub const normalize = mixin.normalize;
            pub const componentMin = mixin.componentMin;
            pub const componentMax = mixin.componentMax;
            pub const componentClamp = mixin.componentClamp;
            pub const lerp = mixin.lerp;
            pub const eql = mixin.eql;
            pub const approxEqAbs = mixin.approxEqAbs;
            pub const approxEqRel = mixin.approxEqRel;
            pub const swizzle = mixin.swizzle;

            pub const addScalar = mixin.addScalar;
            pub const subScalar = mixin.subScalar;
            pub const mulScalar = mixin.mulScalar;
            pub const divScalar = mixin.divScalar;
            pub const modScalar = mixin.modScalar;
            pub const binAndScalar = mixin.binAndScalar;
            pub const binOrScalar = mixin.binOrScalar;
            pub const binXorScalar = mixin.binXorScalar;
            pub const binShlScalar = mixin.binShlScalar;
            pub const binShrScalar = mixin.binShrScalar;
        };

        pub const Mat2 = extern struct {
            fields: [2][2]Real,

            pub const zero = Mat2{
                .fields = .{
                    .{ 0, 0 },
                    .{ 0, 0 },
                },
            };

            pub const identity = Mat2{
                .fields = .{
                    .{ 1, 0 },
                    .{ 0, 1 },
                },
            };
        };

        pub const Mat3 = extern struct {
            fields: [3][3]Real,

            pub const zero = Mat3{
                .fields = .{
                    .{ 0, 0, 0 },
                    .{ 0, 0, 0 },
                    .{ 0, 0, 0 },
                },
            };

            pub const identity = Mat3{
                .fields = .{
                    .{ 1, 0, 0 },
                    .{ 0, 1, 0 },
                    .{ 0, 0, 1 },
                },
            };
        };

        pub const Mat4 = extern struct {
            const Self = @This();

            fields: [4][4]Real align(16),

            pub const zero = Mat4{
                .fields = .{
                    .{ 0, 0, 0, 0 },
                    .{ 0, 0, 0, 0 },
                    .{ 0, 0, 0, 0 },
                    .{ 0, 0, 0, 0 },
                },
            };

            pub const identity = Mat4{
                .fields = .{
                    .{ 1, 0, 0, 0 },
                    .{ 0, 1, 0, 0 },
                    .{ 0, 0, 1, 0 },
                    .{ 0, 0, 0, 1 },
                },
            };

            pub fn format(mat: Self, writer: *std.Io.Writer) !void {
                @setFloatMode(.optimized);
                try writer.writeAll("mat4{");

                inline for (0..4) |i| {
                    const row = mat.fields[i];
                    try writer.print(" ({d:.2} {d:.2} {d:.2} {d:.2})", .{ row[0], row[1], row[2], row[3] });
                }

                try writer.writeAll(" }");
            }

            pub fn mul(a: Self, b: Self) Self {
                @setFloatMode(.optimized);
                @setFloatMode(.optimized);

                var result: Self = undefined;

                inline for (0..4) |col| {
                    inline for (0..4) |row| {
                        var sum: Real = 0;
                        inline for (0..4) |i| {
                            sum += a.fields[col][i] * b.fields[i][row];
                        }
                        result.fields[col][row] = sum;
                    }
                }
                return result;
            }

            pub fn transpose(self: Self) Self {
                @setFloatMode(.optimized);
                var result: Self = undefined;
                inline for (0..4) |col| {
                    inline for (0..4) |row| {
                        result.fields[col][row] = self.fields[row][col];
                    }
                }
                return result;
            }

            pub fn createLook(eye: Vec3, direction: Vec3, up: Vec3) Self {
                @setFloatMode(.optimized);
                const f = direction.normalize();
                const s = f.cross(up).normalize();
                const u = s.cross(f);
                const fneg = f.neg();

                var result = identity;
                result.fields[0][0] = s.x;
                result.fields[1][0] = s.y;
                result.fields[2][0] = s.z;
                result.fields[0][1] = u.x;
                result.fields[1][1] = u.y;
                result.fields[2][1] = u.z;
                result.fields[0][2] = fneg.x;
                result.fields[1][2] = fneg.y;
                result.fields[2][2] = fneg.z;
                result.fields[3][0] = -Vec3.dot(s, eye);
                result.fields[3][1] = -Vec3.dot(u, eye);
                result.fields[3][2] = Vec3.dot(f, eye);

                return result;
            }

            pub fn createLookAt(eye: Vec3, center: Vec3, up: Vec3) Self {
                @setFloatMode(.optimized);
                return createLook(eye, Vec3.sub(center, eye), up);
            }

            pub fn createPerspective(fov: Real, aspect: Real, near: Real, far: Real) Self {
                @setFloatMode(.optimized);
                std.debug.assert(!std.math.approxEqAbs(Real, aspect, 0, std.math.floatEps(Real)));

                const tanHalfFovy = @tan(fov / 2);

                var result = zero;
                switch (api) {
                    .Vulkan => {
                        result.fields[0][0] = 1.0 / (aspect * tanHalfFovy);
                        result.fields[1][1] = -1.0 / tanHalfFovy;
                        result.fields[2][2] = -far / (far - near);
                        result.fields[2][3] = -1;
                        result.fields[3][2] = -(far * near) / (far - near);
                    },
                    .OpenGL => {
                        result.fields[0][0] = 1.0 / (aspect * tanHalfFovy);
                        result.fields[1][1] = 1.0 / tanHalfFovy;
                        result.fields[2][2] = -(far + near) / (far - near);
                        result.fields[2][3] = -1;
                        result.fields[3][2] = -(2 * far * near) / (far - near);
                    },
                }

                return result;
            }

            pub fn createAngleAxis(axis: Vec3, angle: Real) Self {
                @setFloatMode(.optimized);

                const cos = @cos(angle);
                const sin = @sin(angle);

                const normalized = axis.normalize();
                const x = normalized.x;
                const y = normalized.y;
                const z = normalized.z;

                return Self{
                    .fields = .{
                        .{ cos + x * x * (1 - cos), x * y * (1 - cos) + z * sin, x * z * (1 - cos) - y * sin, 0 },
                        .{ y * x * (1 - cos) - z * sin, cos + y * y * (1 - cos), y * z * (1 - cos) + x * sin, 0 },
                        .{ z * x * (1 - cos) + y * sin, z * y * (1 - cos) - x * sin, cos + z * z * (1 - cos), 0 },
                        .{ 0, 0, 0, 1 },
                    },
                };
            }

            pub fn createUniformScale(scale: Real) Self {
                return createScale(scale, scale, scale);
            }

            pub fn createScale(x: Real, y: Real, z: Real) Self {
                return Self{
                    .fields = .{
                        .{ x, 0, 0, 0 },
                        .{ 0, y, 0, 0 },
                        .{ 0, 0, z, 0 },
                        .{ 0, 0, 0, 1 },
                    },
                };
            }

            pub fn createTranslationXYZ(x: Real, y: Real, z: Real) Self {
                return createTranslation(.{ x, y, z });
            }

            pub fn createTranslation(vec: Vec3) Self {
                return Self{
                    .fields = .{
                        .{ 1, 0, 0, 0 },
                        .{ 0, 1, 0, 0 },
                        .{ 0, 0, 1, 0 },
                        .{ vec.x, vec.y, vec.z, 1 },
                    },
                };
            }

            pub fn createOrthogonal(left: Real, right: Real, bottom: Real, top: Real, near: Real, far: Real) Self {
                var result = Self.identity;

                switch (api) {
                    .Vulkan => {
                        result.fields[0][0] = 2 / (right - left);
                        result.fields[1][1] = -2 / (top - bottom);
                        result.fields[2][2] = -1 / (far - near);
                        result.fields[3][0] = -(right + left) / (right - left);
                        result.fields[3][1] = -(top + bottom) / (top - bottom);
                        result.fields[3][2] = -near / (far - near);
                    },
                    .OpenGL => {
                        result.fields[0][0] = 2 / (right - left);
                        result.fields[1][1] = 2 / (top - bottom);
                        result.fields[2][2] = -2 / (far - near);
                        result.fields[3][0] = -(right + left) / (right - left);
                        result.fields[3][1] = -(top + bottom) / (top - bottom);
                        result.fields[3][2] = -(far + near) / (far - near);
                    },
                }
                return result;
            }

            pub fn invert(src: Self) ?Self {
                // https://github.com/stackgl/gl-mat4/blob/master/invert.js
                const a: [16]Real = @bitCast(src.fields);

                const a00 = a[0];
                const a01 = a[1];
                const a02 = a[2];
                const a03 = a[3];
                const a10 = a[4];
                const a11 = a[5];
                const a12 = a[6];
                const a13 = a[7];
                const a20 = a[8];
                const a21 = a[9];
                const a22 = a[10];
                const a23 = a[11];
                const a30 = a[12];
                const a31 = a[13];
                const a32 = a[14];
                const a33 = a[15];

                const b00 = a00 * a11 - a01 * a10;
                const b01 = a00 * a12 - a02 * a10;
                const b02 = a00 * a13 - a03 * a10;
                const b03 = a01 * a12 - a02 * a11;
                const b04 = a01 * a13 - a03 * a11;
                const b05 = a02 * a13 - a03 * a12;
                const b06 = a20 * a31 - a21 * a30;
                const b07 = a20 * a32 - a22 * a30;
                const b08 = a20 * a33 - a23 * a30;
                const b09 = a21 * a32 - a22 * a31;
                const b10 = a21 * a33 - a23 * a31;
                const b11 = a22 * a33 - a23 * a32;

                // Calculate the determinant
                var det = b00 * b11 - b01 * b10 + b02 * b09 + b03 * b08 - b04 * b07 + b05 * b06;

                if (std.math.approxEqAbs(Real, det, 0, 1e-8)) {
                    return null;
                }
                det = 1.0 / det;

                const out = [16]Real{
                    (a11 * b11 - a12 * b10 + a13 * b09) * det, // 0
                    (a02 * b10 - a01 * b11 - a03 * b09) * det, // 1
                    (a31 * b05 - a32 * b04 + a33 * b03) * det, // 2
                    (a22 * b04 - a21 * b05 - a23 * b03) * det, // 3
                    (a12 * b08 - a10 * b11 - a13 * b07) * det, // 4
                    (a00 * b11 - a02 * b08 + a03 * b07) * det, // 5
                    (a32 * b02 - a30 * b05 - a33 * b01) * det, // 6
                    (a20 * b05 - a22 * b02 + a23 * b01) * det, // 7
                    (a10 * b10 - a11 * b08 + a13 * b06) * det, // 8
                    (a01 * b08 - a00 * b10 - a03 * b06) * det, // 9
                    (a30 * b04 - a31 * b02 + a33 * b00) * det, // 10
                    (a21 * b02 - a20 * b04 - a23 * b00) * det, // 11
                    (a11 * b07 - a10 * b09 - a12 * b06) * det, // 12
                    (a00 * b09 - a01 * b07 + a02 * b06) * det, // 13
                    (a31 * b01 - a30 * b03 - a32 * b00) * det, // 14
                    (a20 * b03 - a21 * b01 + a22 * b00) * det, // 15
                };
                return Self{
                    .fields = @as([4][4]Real, @bitCast(out)),
                };
            }
        };

        pub const vec2 = Vec2.new;
        pub const vec3 = Vec3.new;
        pub const vec4 = Vec4.new;
    };
}
