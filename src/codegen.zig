const std = @import("std");
const ast = @import("ast.zig");

const Token = @import("tokenizer.zig").Token;
const Tokenizer = @import("tokenizer.zig").Tokenizer;
const Parser = @import("parser.zig").Parser;

pub fn generate(arena: std.mem.Allocator, tree: ast.Ast) ![]const u8 {
    var generator: CodeGenerator = .{ .arena = arena };

    return generator.run(tree);
}

const CodeGenerator = struct {
    arena: std.mem.Allocator,
    functions: std.array_hash_map.String(ast.Function) = .empty,
    strings: std.array_hash_map.String(void) = .empty,

    fn run(self: *CodeGenerator, tree: ast.Ast) ![]const u8 {
        for (tree.items) |item| {
            if (item == .function) try self.functions.put(self.arena, item.function.name.text, item.function);
        }

        var definitions: std.Io.Writer.Allocating = .init(self.arena);

        for (self.functions.values()) |function| {
            try definitions.writer.writeAll("\n\n");

            try self.writeFunction(&definitions.writer, function);
        }

        var output: std.Io.Writer.Allocating = .init(self.arena);

        for (self.strings.keys(), 0..) |literal, index| {
            try writeConstant(&output.writer, index, literal);
        }

        if (self.strings.count() > 0) try output.writer.writeByte('\n');

        try output.writer.writeAll("declare i32 @puts(ptr)");

        try output.writer.writeAll(definitions.written());

        return output.written();
    }

    fn writeFunction(self: *CodeGenerator, writer: *std.Io.Writer, function: ast.Function) !void {
        const return_type = try returnTypeOf(function);

        try writer.print("define {s} @{s}(", .{ return_type, function.name.text });

        for (function.parameters, 0..) |parameter, index| {
            if (index > 0) try writer.writeAll(", ");

            try writer.print("{s} %{s}", .{ try toLlvmType(parameter.type.text), parameter.name.text });
        }

        try writer.writeAll(") {\n");

        for (function.body) |statement| {
            switch (statement) {
                .call => |call| try self.writeCall(writer, call),
                .@"return" => |result| try writer.print("  ret {s} {s}\n", .{ return_type, result.value.text }),
            }
        }

        try writer.writeAll("}");
    }

    fn writeCall(self: *CodeGenerator, writer: *std.Io.Writer, call: ast.Statement.Call) !void {
        const target = if (call.path.len == 1) self.functions.get(call.path[0].text) else null;

        const function = target orelse {
            if (call.args.len != 1) return error.InvalidArgumentCount;

            return writer.print("  call i32 @puts(ptr {s})\n", .{try self.internString(call.args[0].text)});
        };

        try writer.print("  call {s} @{s}(", .{ try returnTypeOf(function), function.name.text });

        const count = @min(function.parameters.len, call.args.len);

        for (function.parameters[0..count], call.args[0..count], 0..) |parameter, arg, index| {
            if (index > 0) try writer.writeAll(", ");

            const type_name = parameter.type.text;

            const value = if (std.mem.eql(u8, type_name, "str")) try self.internString(arg.text) else arg.text;

            try writer.print("{s} {s}", .{ try toLlvmType(type_name), value });
        }

        try writer.writeAll(")\n");
    }

    fn internString(self: *CodeGenerator, literal: []const u8) ![]const u8 {
        const entry = try self.strings.getOrPut(self.arena, literal);

        return std.fmt.allocPrint(self.arena, "@.str.{d}", .{entry.index});
    }
};

fn returnTypeOf(function: ast.Function) ![]const u8 {
    if (std.mem.eql(u8, function.name.text, "main")) return "i32";

    return toLlvmType(function.return_type.text);
}

fn toLlvmType(type_name: []const u8) ![]const u8 {
    if (std.mem.eql(u8, type_name, "u8")) return "i8";

    if (std.mem.eql(u8, type_name, "str")) return "ptr";

    return error.UnsupportedType;
}

fn writeConstant(writer: *std.Io.Writer, index: usize, literal: []const u8) !void {
    const quoted = literal.len >= 2 and literal[0] == '"' and literal[literal.len - 1] == '"';

    const bytes = if (quoted) literal[1 .. literal.len - 1] else literal;

    try writer.print("@.str.{d} = private constant [{d} x i8] c\"", .{ index, bytes.len + 1 });

    for (bytes) |byte| {
        if (byte >= 32 and byte <= 126 and byte != '"' and byte != '\\') {
            try writer.writeByte(byte);
        } else {
            try writer.print("\\{X:0>2}", .{byte});
        }
    }

    try writer.writeAll("\\00\"\n");
}

test "generates source" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena_state.deinit();

    const arena = arena_state.allocator();

    var tokenizer = Tokenizer.init(
        \\use std::io;
        \\
        \\fn main() u8 {
        \\  io::println("Hello, world!");
        \\
        \\  return 0;
        \\}
        \\
    );

    var parser = Parser.init(arena, &tokenizer);

    const tree = try parser.parse();

    const ir = try generate(arena, tree);

    try std.testing.expectEqualStrings(
        \\@.str.0 = private constant [14 x i8] c"Hello, world!\00"
        \\
        \\declare i32 @puts(ptr)
        \\
        \\define i32 @main() {
        \\  call i32 @puts(ptr @.str.0)
        \\  ret i32 0
        \\}
    , ir);
}
