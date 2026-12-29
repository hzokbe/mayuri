const std = @import("std");
const ast = @import("ast.zig");

const Token = @import("tokenizer.zig").Token;
const Tokenizer = @import("tokenizer.zig").Tokenizer;
const Parser = @import("parser.zig").Parser;

pub const Diagnostic = struct {
    message: []const u8,
    line: ?u32 = null,
    column: ?u32 = null,
};

pub const NativeFunction = struct {
    parameter_types: []const []const u8,
    return_type: []const u8,
};

const NativeEntry = struct { []const u8, NativeFunction };

const natives = std.StaticStringMap(NativeFunction).initComptime(nativeEntries(@import("runtime.zig"), ""));

fn nativeEntries(comptime namespace: type, comptime prefix: []const u8) []const NativeEntry {
    var entries: []const NativeEntry = &.{};

    for (@typeInfo(namespace).@"struct".decl_names) |name| {
        const value = @field(namespace, name);

        const path = prefix ++ name;

        if (@TypeOf(value) == type) {
            entries = entries ++ nativeEntries(value, path ++ "::");
        } else {
            entries = entries ++ &[_]NativeEntry{.{ path, nativeFunction(@TypeOf(value)) }};
        }
    }

    return entries;
}

fn nativeFunction(comptime T: type) NativeFunction {
    const info = @typeInfo(T).@"fn";

    var parameter_types: [info.param_types.len][]const u8 = undefined;

    for (&parameter_types, info.param_types) |*name, parameter_type| name.* = typeName(parameter_type.?);

    const final_types = parameter_types;

    return .{ .parameter_types = &final_types, .return_type = typeName(info.return_type.?) };
}

fn typeName(comptime T: type) []const u8 {
    return switch (T) {
        []const u8 => "str",
        u8 => "u8",
        void => "void",
        else => @compileError("unsupported runtime type: " ++ @typeName(T)),
    };
}

pub fn analyze(arena: std.mem.Allocator, tree: ast.Ast) ![]const Diagnostic {
    var analyzer: Analyzer = .{ .arena = arena };

    try analyzer.run(tree);

    return analyzer.diagnostics.toOwnedSlice(arena);
}

const Analyzer = struct {
    arena: std.mem.Allocator,
    symbols: std.StringHashMapUnmanaged(ast.Item) = .empty,
    diagnostics: std.ArrayList(Diagnostic) = .empty,

    fn run(self: *Analyzer, tree: ast.Ast) !void {
        try self.collectSymbols(tree);

        try self.checkEntryPoint();

        for (tree.items) |item| {
            if (item == .function) try self.checkBody(item.function);
        }
    }

    fn collectSymbols(self: *Analyzer, tree: ast.Ast) !void {
        for (tree.items) |item| {
            const token = switch (item) {
                .use => |use| use.paths[use.paths.len - 1],
                .function => |function| function.name,
            };

            const entry = try self.symbols.getOrPut(self.arena, token.text);

            if (entry.found_existing) {
                try self.report(token, "duplicate symbol: '{s}'", .{token.text});
            } else {
                entry.value_ptr.* = item;
            }
        }
    }

    fn checkEntryPoint(self: *Analyzer) !void {
        const symbol = self.symbols.get("main");

        if (symbol == null or symbol.? != .function) {
            return self.diagnostics.append(self.arena, .{ .message = "missing main function" });
        }

        const main = symbol.?.function;

        if (main.parameters.len != 0) {
            try self.report(main.name, "main function must not have parameters", .{});
        }

        if (!std.mem.eql(u8, main.return_type.text, "u8")) {
            try self.report(main.return_type, "main must return 'u8', but returns '{s}'", .{main.return_type.text});
        }
    }

    fn checkBody(self: *Analyzer, function: ast.Function) !void {
        for (function.body) |statement| {
            switch (statement) {
                .call => |call| try self.checkCall(call),
                .@"return" => |result| try self.checkReturnValue(function, result.value),
            }
        }

        try self.checkReturnPosition(function);
    }

    fn checkCall(self: *Analyzer, call: ast.Statement.Call) !void {
        const callee = call.path[0];

        const name = try self.joinPath(call.path);

        const parameter_types = try self.resolve(call.path) orelse {
            return self.report(callee, "unresolved function '{s}'", .{name});
        };

        if (parameter_types.len != call.args.len) {
            return self.report(callee, "'{s}' expects {d} arguments, but got {d}", .{
                name, parameter_types.len, call.args.len,
            });
        }

        for (call.args, parameter_types, 1..) |arg, expected, position| {
            try self.checkArgument(name, position, expected, arg);
        }
    }

    fn resolve(self: *Analyzer, path: []const Token) !?[]const []const u8 {
        var full_path = path;

        if (self.symbols.get(path[0].text)) |symbol| switch (symbol) {
            .use => |use| full_path = try std.mem.concat(self.arena, Token, &.{ use.paths, path[1..] }),
            .function => |function| if (path.len == 1) return try self.parameterTypes(function),
        };

        if (full_path.len == 1) return null;

        const native = natives.get(try self.joinPath(full_path)) orelse return null;

        return native.parameter_types;
    }

    fn parameterTypes(self: *Analyzer, function: ast.Function) ![]const []const u8 {
        const types = try self.arena.alloc([]const u8, function.parameters.len);

        for (types, function.parameters) |*item, parameter| item.* = parameter.type.text;

        return types;
    }

    fn checkArgument(self: *Analyzer, call_name: []const u8, position: usize, expected: []const u8, arg: Token) !void {
        const actual = literalType(arg.kind);

        if (!std.mem.eql(u8, actual, expected)) {
            try self.report(arg, "argument {d} of '{s}' expects '{s}', but got '{s}'", .{
                position, call_name, expected, actual,
            });
        } else if (arg.kind == .number_literal and !fitsInU8(arg.text)) {
            try self.report(arg, "argument {d} of '{s}': '{s}' does not fit in '{s}'", .{
                position, call_name, arg.text, expected,
            });
        }
    }

    fn checkReturnValue(self: *Analyzer, function: ast.Function, value: Token) !void {
        const name = function.name.text;

        const return_type = function.return_type.text;

        if (!std.mem.eql(u8, return_type, "u8")) {
            try self.report(function.return_type, "unsupported return type '{s}' in '{s}'", .{ return_type, name });
        } else if (value.kind != .number_literal) {
            try self.report(value, "return value in '{s}' must be a number literal", .{name});
        } else if (!fitsInU8(value.text)) {
            try self.report(value, "return value '{s}' in '{s}' does not fit in '{s}'", .{
                value.text, name, return_type,
            });
        }
    }

    fn checkReturnPosition(self: *Analyzer, function: ast.Function) !void {
        const name = function.name.text;

        for (function.body, 1..) |statement, next| {
            if (statement != .@"return") continue;

            if (next == function.body.len) return;

            const token = switch (function.body[next]) {
                .call => |call| call.path[0],
                .@"return" => |result| result.value,
            };

            return self.report(token, "unreachable code after return in '{s}'", .{name});
        }

        try self.report(function.name, "missing return statement in '{s}'", .{name});
    }

    fn joinPath(self: *Analyzer, path: []const Token) ![]const u8 {
        const parts = try self.arena.alloc([]const u8, path.len);

        for (parts, path) |*part, token| part.* = token.text;

        return std.mem.join(self.arena, "::", parts);
    }

    fn report(self: *Analyzer, token: Token, comptime format: []const u8, args: anytype) !void {
        try self.diagnostics.append(self.arena, .{
            .message = try std.fmt.allocPrint(self.arena, format, args),
            .line = token.line,
            .column = token.column,
        });
    }
};

fn literalType(kind: Token.Kind) []const u8 {
    return switch (kind) {
        .string_literal => "str",
        .number_literal => "u8",
        else => "unknown",
    };
}

fn fitsInU8(text: []const u8) bool {
    _ = std.fmt.parseInt(u8, text, 10) catch return false;
    return true;
}

test "analyze source" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var tokenizer = Tokenizer.init(
        \\use io;
        \\
        \\fn main() u8 {
        \\  println("Hello, world!");
        \\
        \\  return 0;
        \\}
        \\
    );

    var parser = Parser.init(arena, &tokenizer);

    const tree = try parser.parse();

    const diagnostics = try analyze(arena, tree);

    try std.testing.expectEqual(0, diagnostics.len);
}
