const std = @import("std");

const System = @import("system.zig").System;

pub const Executable = struct {
    allocator: std.mem.Allocator,
    name: []const u8,
    path: []const u8,

    pub fn deinit(self: Executable) void {
        self.allocator.free(self.path);
    }
};

// TODO: remove ctx and pass in what's needed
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
        const file_stats = std.Io.Dir.statFile(dir, io, target, .{}) catch continue;

        if (file_stats.kind == .file and (@backingInt(file_stats.permissions) & 0o111) != 0) {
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
