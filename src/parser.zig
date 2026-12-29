const std = @import("std");
const ast = @import("ast.zig");

const Tokenizer = @import("tokenizer.zig").Tokenizer;
const Token = @import("tokenizer.zig").Token;

pub const Parser = struct {
    arena: std.mem.Allocator,
    tokenizer: *Tokenizer,
    lookahead: ?Token = null,
    diagnostic: ?Diagnostic = null,

    pub const Diagnostic = struct {
        expected: []const Token.Kind,
        actual: Token,
    };

    pub fn init(arena: std.mem.Allocator, tokenizer: *Tokenizer) Parser {
        return .{ .arena = arena, .tokenizer = tokenizer };
    }

    pub fn parse(self: *Parser) !ast.Ast {
        var items: std.ArrayList(ast.Item) = .empty;

        while (true) {
            const token = try self.next();

            try items.append(self.arena, switch (token.kind) {
                .use_keyword => .{ .use = try self.parseUse() },
                .fn_keyword => .{ .function = try self.parseFunction() },
                .end_of_file => break,
                else => return self.fail(&.{ .use_keyword, .fn_keyword, .end_of_file }, token),
            });
        }

        return .{ .items = try items.toOwnedSlice(self.arena) };
    }

    fn parseUse(self: *Parser) !ast.Use {
        var paths: std.ArrayList(Token) = .empty;

        while (true) {
            try paths.append(self.arena, try self.expect(&.{.identifier}));

            const separator = try self.expect(&.{ .path_separator, .semicolon });

            if (separator.kind == .semicolon) break;
        }

        return .{ .paths = try paths.toOwnedSlice(self.arena) };
    }

    fn parseFunction(self: *Parser) !ast.Function {
        const name = try self.expect(&.{.identifier});

        const parameters = try self.parseParameters();

        const return_type = try self.expect(&.{.identifier});

        const body = try self.parseBlock();

        return .{
            .name = name,
            .parameters = parameters,
            .return_type = return_type,
            .body = body,
        };
    }

    fn parseParameters(self: *Parser) ![]const ast.Function.Parameter {
        _ = try self.expect(&.{.left_parenthesis});

        var parameters: std.ArrayList(ast.Function.Parameter) = .empty;

        while (true) {
            const name = try self.expect(&.{ .identifier, .right_parenthesis });

            if (name.kind == .right_parenthesis) break;

            const parameter_type = try self.expect(&.{.identifier});

            try parameters.append(self.arena, .{ .name = name, .type = parameter_type });
        }

        return parameters.toOwnedSlice(self.arena);
    }

    fn parseBlock(self: *Parser) ![]const ast.Statement {
        _ = try self.expect(&.{.left_brace});

        var statements: std.ArrayList(ast.Statement) = .empty;

        while (true) {
            const token = try self.next();

            try statements.append(self.arena, switch (token.kind) {
                .identifier => .{ .call = try self.parseCall(token) },
                .return_keyword => .{ .@"return" = .{
                    .value = try self.expect(&.{ .number_literal, .string_literal }),
                } },
                .right_brace => break,
                else => return self.fail(&.{ .identifier, .return_keyword, .right_brace }, token),
            });

            _ = try self.expect(&.{.semicolon});
        }

        return statements.toOwnedSlice(self.arena);
    }

    fn parseCall(self: *Parser, first: Token) !ast.Statement.Call {
        var path: std.ArrayList(Token) = .empty;

        try path.append(self.arena, first);

        while ((try self.expect(&.{ .path_separator, .left_parenthesis })).kind == .path_separator) {
            try path.append(self.arena, try self.expect(&.{.identifier}));
        }

        return .{
            .path = try path.toOwnedSlice(self.arena),
            .args = try self.parseCallArgs(),
        };
    }

    fn parseCallArgs(self: *Parser) ![]const Token {
        var args: std.ArrayList(Token) = .empty;

        while (true) {
            const arg = try self.expect(&.{ .string_literal, .number_literal, .identifier, .right_parenthesis });

            if (arg.kind == .right_parenthesis) break;

            try args.append(self.arena, arg);
        }

        return args.toOwnedSlice(self.arena);
    }

    fn expect(self: *Parser, comptime expected: []const Token.Kind) !Token {
        const token = try self.next();

        if (std.mem.indexOfScalar(Token.Kind, expected, token.kind) == null) {
            return self.fail(expected, token);
        }

        return token;
    }

    fn next(self: *Parser) !Token {
        const token = try self.peek();

        self.lookahead = null;

        return token;
    }

    fn peek(self: *Parser) !Token {
        if (self.lookahead == null) self.lookahead = self.tokenizer.next();

        return self.lookahead.?;
    }

    fn fail(self: *Parser, comptime expected: []const Token.Kind, actual: Token) error{UnexpectedToken} {
        self.diagnostic = .{ .expected = expected, .actual = actual };

        return error.UnexpectedToken;
    }
};

test "parse source" {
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

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);

    defer arena.deinit();

    var parser: Parser = .init(arena.allocator(), &tokenizer);

    const expected: ast.Ast = comptime .{
        .items = &.{
            useItem(&.{ identifier("std", 1, 5), identifier("io", 1, 10) }),
            functionItem(identifier("main", 3, 4), &.{}, identifier("u8", 3, 11), &.{
                callStatement(
                    &.{ identifier("io", 4, 3), identifier("println", 4, 7) },
                    &.{createToken(.string_literal, "\"Hello, world!\"", 4, 15)},
                ),
                returnStatement(createToken(.number_literal, "0", 6, 10)),
            }),
        },
    };

    try std.testing.expectEqualDeep(expected, try parser.parse());
}

fn useItem(paths: []const Token) ast.Item {
    return .{ .use = .{ .paths = paths } };
}

fn functionItem(
    name: Token,
    parameters: []const ast.Function.Parameter,
    return_type: Token,
    body: []const ast.Statement,
) ast.Item {
    return .{ .function = .{
        .name = name,
        .parameters = parameters,
        .return_type = return_type,
        .body = body,
    } };
}

fn callStatement(path: []const Token, args: []const Token) ast.Statement {
    return .{ .call = .{ .path = path, .args = args } };
}

fn returnStatement(value: Token) ast.Statement {
    return .{ .@"return" = .{ .value = value } };
}

fn identifier(text: []const u8, line: u32, column: u32) Token {
    return createToken(.identifier, text, line, column);
}

fn createToken(kind: Token.Kind, text: []const u8, line: u32, column: u32) Token {
    return .{ .kind = kind, .text = text, .line = line, .column = column };
}
