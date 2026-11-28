const std = @import("std");
const BuiltinType = @import("system.zig").BuiltinType;
const System = @import("system.zig").System;

pub const Executable = struct {
    allocator: std.mem.Allocator,
    name: []const u8,
    path: []const u8,

    pub fn find(
        io: std.Io,
        allocator: std.mem.Allocator,
        path: []const u8,
        target: []const u8,
    ) !?Executable {
        var iter_path = std.mem.splitScalar(u8, path, std.fs.path.delimiter);
        while (iter_path.next()) |dir_path| {
            const cmd_path = try std.fs.path.join(allocator, &.{ dir_path, target });
            var owned = true;
            defer if (owned) allocator.free(cmd_path);

            std.Io.Dir.accessAbsolute(io, cmd_path, .{}) catch continue;

            const dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{}) catch continue;
            // get dir
            // const file_stats = std.Io.Dir.statFile(dir, io, target, .{}) catch continue;
            //
            // if (file_stats.kind == .file and (@backingInt(file_stats.permissions) & 0o111) != 0) {
            if (isExecutable(io, dir, target)) {
                owned = false;
                return .{
                    .allocator = allocator,
                    .name = target,
                    .path = cmd_path,
                };
            }
        }
        return null;
    }

    pub fn deinit(self: Executable) void {
        self.allocator.free(self.path);
    }
};

pub const CommandList = struct {
    names: std.ArrayList([]const u8) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn init(
        io: std.Io,
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !CommandList {
        const arena = std.heap.ArenaAllocator.init(allocator);

        var exe_list = CommandList{
            .arena = arena,
        };
        const arena_allocator = exe_list.arena.allocator();

        inline for (comptime std.enums.values(BuiltinType)) |cmd| {
            try exe_list.put(arena_allocator, cmd.name());
        }

        var iter_path = std.mem.splitScalar(u8, path, std.fs.path.delimiter);
        while (iter_path.next()) |dir_path| {
            const dir = std.Io.Dir.openDirAbsolute(io, dir_path, .{ .iterate = true }) catch continue;
            var iter_dir = dir.iterate();
            while (try iter_dir.next(io)) |entry| {
                if (entry.kind == .file and isExecutable(io, dir, entry.name)) {
                    const name_dupe = arena_allocator.dupe(u8, entry.name) catch continue;

                    try exe_list.put(arena_allocator, name_dupe);
                }
            }
        }
        return exe_list;
    }

    fn compareFn(lhs: []const u8, rhs: []const u8) std.math.Order {
        // return std.ascii.orderIgnoreCase(lhs, rhs);
        return std.mem.order(u8, lhs, rhs);
    }

    fn put(self: *CommandList, allocator: std.mem.Allocator, cmd_name: []const u8) !void {
        // stealing this from https://github.com/CogitatorTech/ordered/blob/main/src/ordered/sorted_set.zig#L46
        const idx = std.sort.lowerBound([]const u8, self.names.items, cmd_name, compareFn);

        // std.sort.lowerBound returns items.len if no items element is .lt cmd_name
        // also check for duplicates
        if (idx < self.names.items.len and compareFn(self.names.items[idx], cmd_name) == .eq) {
            return;
        }

        try self.names.insert(allocator, idx, cmd_name);
    }

    pub fn deinit(self: *CommandList) void {
        self.arena.deinit();
    }
};

fn isExecutable(
    io: std.Io,
    dir: std.Io.Dir,
    sub_path: []const u8,
) bool {
    const file_stats = std.Io.Dir.statFile(dir, io, sub_path, .{}) catch
        return false;

    if (file_stats.kind == .file and (@backingInt(file_stats.permissions) & 0o111) != 0)
        return true;

    return false;
}
