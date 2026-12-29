const std = @import("std");

pub const Token = struct {
    kind: Kind,
    text: []const u8,
    line: u32,
    column: u32,

    pub const Kind = enum {
        use_keyword,
        fn_keyword,
        return_keyword,

        identifier,
        string_literal,
        number_literal,

        path_separator,
        semicolon,

        left_parenthesis,
        right_parenthesis,
        left_brace,
        right_brace,

        invalid,

        end_of_file,
    };
};

const keywords = std.StaticStringMap(Token.Kind).initComptime(.{
    .{ "use", .use_keyword },
    .{ "fn", .fn_keyword },
    .{ "return", .return_keyword },
});

pub const Tokenizer = struct {
    source: []const u8,
    index: usize = 0,
    line: u32 = 1,
    column: u32 = 1,

    pub fn init(source: []const u8) Tokenizer {
        return .{ .source = source };
    }

    pub fn peek(self: Tokenizer) Token {
        var copy = self;

        return copy.next();
    }

    pub fn next(self: *Tokenizer) Token {
        self.skipTrivia();

        const start = self.index;

        const line = self.line;

        const column = self.column;

        const kind = self.scan();

        return .{
            .text = self.source[start..self.index],
            .kind = kind,
            .line = line,
            .column = column,
        };
    }

    fn scan(self: *Tokenizer) Token.Kind {
        const byte = self.current() orelse return .end_of_file;

        self.advance();

        return switch (byte) {
            'a'...'z', 'A'...'Z', '_' => self.scanIdentifier(),
            '"' => self.scanString(),
            '0'...'9' => self.scanNumber(),
            ':' => if (self.match(':')) .path_separator else .invalid,
            ';' => .semicolon,
            '(' => .left_parenthesis,
            ')' => .right_parenthesis,
            '{' => .left_brace,
            '}' => .right_brace,
            else => self.scanInvalid(),
        };
    }

    fn scanIdentifier(self: *Tokenizer) Token.Kind {
        const start = self.index - 1;

        self.skipWord();

        return keywords.get(self.source[start..self.index]) orelse .identifier;
    }

    fn scanString(self: *Tokenizer) Token.Kind {
        while (self.current()) |byte| {
            if (byte == '\n') break;

            self.advance();

            if (byte == '"') return .string_literal;

            if (byte == '\\') {
                const escaped = self.current() orelse break;

                if (escaped == '\n') break;

                self.advance();
            }
        }

        return .invalid;
    }

    fn scanNumber(self: *Tokenizer) Token.Kind {
        self.skipDigits();

        if (self.current() == '.' and self.index + 1 < self.source.len and std.ascii.isDigit(self.source[self.index + 1])) {
            self.advance();

            self.skipDigits();
        }

        const suffix_start = self.index;

        self.skipWord();

        return if (self.index == suffix_start) .number_literal else .invalid;
    }

    fn scanInvalid(self: *Tokenizer) Token.Kind {
        while (self.current()) |byte| {
            if (byte & 0xC0 != 0x80) break;

            self.advance();
        }

        return .invalid;
    }

    fn skipTrivia(self: *Tokenizer) void {
        while (self.current()) |byte| {
            if (std.ascii.isWhitespace(byte)) {
                self.advance();
            } else if (std.mem.startsWith(u8, self.source[self.index..], "//")) {
                self.skipLine();
            } else break;
        }
    }

    fn skipLine(self: *Tokenizer) void {
        while (self.current()) |byte| {
            if (byte == '\n') break;

            self.advance();
        }
    }

    fn skipWord(self: *Tokenizer) void {
        while (self.current()) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_') break;

            self.advance();
        }
    }

    fn skipDigits(self: *Tokenizer) void {
        while (self.current()) |byte| {
            if (!std.ascii.isDigit(byte) and byte != '_') break;

            self.advance();
        }
    }

    fn current(self: Tokenizer) ?u8 {
        return if (self.index < self.source.len) self.source[self.index] else null;
    }

    fn match(self: *Tokenizer, expected: u8) bool {
        if (self.current() != expected) return false;

        self.advance();

        return true;
    }

    fn advance(self: *Tokenizer) void {
        if (self.source[self.index] == '\n') {
            self.line += 1;

            self.column = 1;
        } else {
            self.column += 1;
        }

        self.index += 1;
    }
};

test "tokenizes source" {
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

    const expected = [_]Token.Kind{
        .use_keyword,       .identifier,  .path_separator,   .identifier,
        .semicolon,         .fn_keyword,  .identifier,       .left_parenthesis,
        .right_parenthesis, .identifier,  .left_brace,       .identifier,
        .path_separator,    .identifier,  .left_parenthesis, .string_literal,
        .right_parenthesis, .semicolon,   .return_keyword,   .number_literal,
        .semicolon,         .right_brace,
    };

    for (expected) |kind| {
        try std.testing.expectEqual(kind, tokenizer.peek().kind);

        try std.testing.expectEqual(kind, tokenizer.next().kind);
    }
}
