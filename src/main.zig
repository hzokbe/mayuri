const std = @import("std");

const Tokenizer = @import("tokenizer.zig").Tokenizer;
const Parser = @import("parser.zig").Parser;
const analyze = @import("analyzer.zig").analyze;
const generate = @import("codegen.zig").generate;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();

    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);

    if (args.len != 2) {
        std.debug.print("usage: {s} <file>\n", .{args[0]});

        std.process.exit(1);
    }

    const path = args[1];

    const source = try std.Io.Dir.cwd().readFileAllocOptions(io, path, arena, .unlimited, .of(u8), 0);

    var tokenizer = Tokenizer.init(source);

    var parser = Parser.init(arena, &tokenizer);

    const tree = try parser.parse();

    const diagnostics = try analyze(arena, tree);

    for (diagnostics) |diagnostic| {
        if (diagnostic.line) |line| {
            std.debug.print("{s}:{d}:{d}: error: {s}\n", .{ path, line, diagnostic.column.?, diagnostic.message });
        } else {
            std.debug.print("{s}: error: {s}\n", .{ path, diagnostic.message });
        }
    }

    if (diagnostics.len > 0) std.process.exit(1);

    const stem = std.fs.path.stem(path);

    const output = if (std.fs.path.extension(path).len > 0) stem else try std.mem.concat(arena, u8, &.{ stem, ".out" });

    const ir_path = try std.mem.concat(arena, u8, &.{ stem, ".ll" });

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = ir_path, .data = try generate(arena, tree) });

    var child = try std.process.spawn(io, .{ .argv = &.{ "zig", "cc", ir_path, "-o", output, "-Wno-override-module" } });

    const term = try child.wait(io);

    if (term != .exited or term.exited != 0) std.process.exit(1);
}
