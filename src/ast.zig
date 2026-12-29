const Token = @import("tokenizer.zig").Token;

pub const Ast = struct {
    items: []const Item,
};

pub const Item = union(enum) {
    use: Use,
    function: Function,
};

pub const Use = struct {
    paths: []const Token,
};

pub const Function = struct {
    name: Token,
    parameters: []const Parameter,
    return_type: Token,
    body: []const Statement,

    pub const Parameter = struct {
        name: Token,
        type: Token,
    };
};

pub const Statement = union(enum) {
    call: Call,
    @"return": Return,

    pub const Call = struct {
        path: []const Token,
        args: []const Token,
    };

    pub const Return = struct {
        value: Token,
    };
};
