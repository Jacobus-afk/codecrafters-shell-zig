const std = @import("std");

const sys = @import("system.zig");
const exe = @import("executable.zig");

const BuiltinKind = sys.BuiltinKind;
const CommandKind = sys.CommandKind;
const TokenKind = sys.TokenKind;

const ArgState = enum {
    single_quoted,
    double_quoted,
    separator,
    normal,
    escaped,
    redirected,
    background,
    piped,
};

pub const Token = struct {
    kind: TokenKind = .argument,
    command_kind: CommandKind = .unknown,
    builtin_kind: BuiltinKind = .unknown,
    string: []const u8 = "",
};

// TODO: Add options as a type
pub const Lexer = struct {
    ctx: *sys.System,
    arena: std.heap.ArenaAllocator,
    args_string: []const u8 = "",
    tokens: std.ArrayList(Token) = .empty,

    pub fn init(
        ctx: *sys.System,
        input: []const u8,
    ) !Lexer {
        const arena = std.heap.ArenaAllocator.init(ctx.allocator);

        var analyzer = Lexer{
            .ctx = ctx,
            .arena = arena,
        };

        errdefer analyzer.arena.deinit();

        try analyzer.convertToTokens(input);

        return analyzer;
    }

    fn convertToTokens(
        self: *Lexer,
        input: []const u8,
    ) !void {
        const arena_allocator = self.arena.allocator();

        if (input.len == 0) {
            const cmd_arg = Token{
                .kind = .command,
                .command_kind = .empty,
            };

            try self.tokens.append(arena_allocator, cmd_arg);
            return;
        }

        var parsed_arg = std.ArrayList(u8).empty;

        var arg_state = ArgState.normal;
        var prev_arg_state = ArgState.normal;

        for (input) |char| {
            const resp = updateArgState(char, &arg_state, &prev_arg_state);
            if (resp.skip_character) continue;

            if (arg_state == .separator) {
                var arg = Token{
                    .string = try parsed_arg.toOwnedSlice(arena_allocator),
                };

                if (self.tokens.items.len == 0) arg.kind = .command;

                if (prev_arg_state == .redirected) arg.kind = .redirection;
                if (prev_arg_state == .piped) arg.kind = .pipe;

                try self.tokens.append(arena_allocator, arg);
            } else {
                try parsed_arg.append(arena_allocator, char);
            }
        }

        if (parsed_arg.items.len > 0) {
            var arg = Token{
                .string = try parsed_arg.toOwnedSlice(arena_allocator),
            };

            if (self.tokens.items.len == 0) arg.kind = .command;

            if (prev_arg_state == .redirected) arg.kind = .redirection;
            if (prev_arg_state == .piped) arg.kind = .pipe;
            if (arg_state == .background) arg.kind = .background;

            try self.tokens.append(arena_allocator, arg);
        }

        try buildArgsString(self, arena_allocator);
    }

    fn buildArgsString(self: *Lexer, arena_allocator: std.mem.Allocator) !void {
        var parsed_args_string = std.ArrayList(u8).empty;
        if (self.tokens.items.len < 2) return;

        try parsed_args_string.appendSlice(arena_allocator, self.tokens.items[1].string);
        var idx: usize = 2;
        while (idx < self.tokens.items.len) : (idx += 1) {
            try parsed_args_string.append(arena_allocator, ' ');
            try parsed_args_string.appendSlice(arena_allocator, self.tokens.items[idx].string);
        }

        self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);
    }

    fn updateArgState(char: u8, arg_state: *ArgState, prev_arg_state: *ArgState) struct { skip_character: bool } {
        if (arg_state.* == .escaped) {
            if (prev_arg_state.* == .separator) {
                arg_state.* = .normal;
            } else arg_state.* = prev_arg_state.*;

            return .{ .skip_character = false };
        }
        prev_arg_state.* = arg_state.*;
        switch (char) {
            '\\' => {
                switch (arg_state.*) {
                    .single_quoted => return .{ .skip_character = false },
                    else => {
                        arg_state.* = .escaped;
                        return .{ .skip_character = true };
                    },
                }
            },

            '"' => {
                switch (arg_state.*) {
                    .single_quoted => return .{ .skip_character = false },
                    .double_quoted => {
                        arg_state.* = .normal;
                        return .{ .skip_character = true };
                    },
                    else => {
                        arg_state.* = .double_quoted;
                        return .{ .skip_character = true };
                    },
                }
            },

            '\'' => {
                switch (arg_state.*) {
                    .double_quoted => return .{ .skip_character = false },
                    .single_quoted => {
                        arg_state.* = .normal;
                        return .{ .skip_character = true };
                    },
                    else => {
                        arg_state.* = .single_quoted;
                        return .{ .skip_character = true };
                    },
                }
            },

            ' ', '\n', '\t' => {
                switch (arg_state.*) {
                    .separator => return .{ .skip_character = true },
                    .single_quoted, .double_quoted => return .{ .skip_character = false },
                    else => arg_state.* = .separator,
                }
            },

            '>' => {
                switch (arg_state.*) {
                    .single_quoted, .double_quoted, .escaped => return .{ .skip_character = false },
                    else => arg_state.* = .redirected,
                }
            },

            '&' => {
                switch (arg_state.*) {
                    .single_quoted, .double_quoted, .escaped => return .{ .skip_character = false },
                    else => arg_state.* = .background,
                }
            },

            '|' => {
                switch (arg_state.*) {
                    .single_quoted, .double_quoted, .escaped => return .{ .skip_character = false },
                    else => arg_state.* = .piped,
                }
            },

            else => {
                if (arg_state.* != .single_quoted and arg_state.* != .double_quoted) arg_state.* = .normal;
            },
        }
        return .{ .skip_character = false };
    }

    pub fn deinit(self: *Lexer) void {
        self.tokens.deinit(self.arena.allocator());

        self.arena.deinit();
    }
};
