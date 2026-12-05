// SPDX-License-Identifier: GPL-3.0-or-later
//
// vdsign - minimal Ed25519 (RFC 8032) signing tool for VeraDroid offline
// upgrade packages. Zero dependencies beyond the Zig standard library.
//
//   vdsign keygen [--force] <priv-file> <pub-file>
//   vdsign sign <priv-file> <msg-file> <sig-file>
//   vdsign verify <pub-file> <msg-file> <sig-file>
//
// Keys and signatures are stored as lowercase hex plus a trailing newline:
//   private key = 64 hex chars (32-byte RFC 8032 seed), mode 0600
//   public key  = 64 hex chars (32-byte compressed point), mode 0644
//   signature   = 128 hex chars (64-byte R || S), mode 0644
//
// Exit codes: 0 success / valid signature, 1 invalid signature,
//             2 usage, I/O, parse or key errors.

const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;

const max_key_file = 4096;
const max_msg_file = 16 * 1024 * 1024;

fn usage() noreturn {
    std.debug.print(
        \\usage:
        \\  vdsign keygen [--force] <priv-file> <pub-file>
        \\  vdsign sign <priv-file> <msg-file> <sig-file>
        \\  vdsign verify <pub-file> <msg-file> <sig-file>
        \\
    , .{});
    std.process.exit(2);
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("vdsign: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

/// Read a small file (keys/signatures) or a message bounded by max_msg_file.
fn readFile(allocator: std.mem.Allocator, path: []const u8, max_bytes: usize) []u8 {
    const file = std.fs.cwd().openFile(path, .{}) catch |err|
        fail("cannot open {s}: {s}", .{ path, @errorName(err) });
    defer file.close();
    return file.readToEndAlloc(allocator, max_bytes) catch |err| switch (err) {
        error.FileTooBig => fail("{s} is larger than {} bytes", .{ path, max_bytes }),
        else => fail("cannot read {s}: {s}", .{ path, @errorName(err) }),
    };
}

/// Parse exactly `n` bytes encoded as 2*n hex chars, ignoring surrounding whitespace.
fn readHex(comptime n: usize, allocator: std.mem.Allocator, path: []const u8, what: []const u8) [n]u8 {
    const raw = readFile(allocator, path, max_key_file);
    defer allocator.free(raw);
    const text = std.mem.trim(u8, raw, " \t\r\n");
    if (text.len != n * 2)
        fail("invalid {s} in {s}: expected {} hex chars, got {}", .{ what, path, n * 2, text.len });
    var out: [n]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, text) catch
        fail("invalid {s} in {s}: not hexadecimal", .{ what, path });
    return out;
}

/// Write `bytes` as lowercase hex + newline. Never follows a planted symlink:
/// an existing entry is unlinked first and the file is created O_EXCL.
fn writeHexFile(path: []const u8, bytes: anytype, mode: std.fs.File.Mode, force: bool) void {
    const cwd = std.fs.cwd();
    if (force) {
        cwd.deleteFile(path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => fail("cannot replace {s}: {s}", .{ path, @errorName(err) }),
        };
    }
    const file = cwd.createFile(path, .{ .exclusive = true, .mode = mode }) catch |err| switch (err) {
        error.PathAlreadyExists => fail("{s} already exists (use --force to overwrite)", .{path}),
        else => fail("cannot create {s}: {s}", .{ path, @errorName(err) }),
    };
    defer file.close();
    file.chmod(mode) catch |err|
        fail("cannot chmod {s}: {s}", .{ path, @errorName(err) });
    const hex = std.fmt.bytesToHex(bytes, .lower);
    file.writeAll(&hex) catch |err|
        fail("cannot write {s}: {s}", .{ path, @errorName(err) });
    file.writeAll("\n") catch |err|
        fail("cannot write {s}: {s}", .{ path, @errorName(err) });
}

fn cmdKeygen(args: []const [:0]u8) void {
    var force = false;
    var files: [2][]const u8 = undefined;
    var n: usize = 0;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--force")) {
            force = true;
            continue;
        }
        if (arg.len > 0 and arg[0] == '-') fail("unknown option: {s}", .{arg});
        if (n == 2) usage();
        files[n] = arg;
        n += 1;
    }
    if (n != 2) usage();

    const kp = Ed25519.KeyPair.create(null) catch fail("cannot generate key pair", .{});
    const seed = kp.secret_key.seed();
    const pub_bytes = kp.public_key.toBytes();
    writeHexFile(files[0], seed, 0o600, force);
    writeHexFile(files[1], pub_bytes, 0o644, force);
}

fn cmdSign(allocator: std.mem.Allocator, args: []const [:0]u8) void {
    if (args.len != 3) usage();
    const seed = readHex(32, allocator, args[0], "private key seed");
    const kp = Ed25519.KeyPair.create(seed) catch fail("invalid private key seed", .{});
    const msg = readFile(allocator, args[1], max_msg_file);
    defer allocator.free(msg);
    const sig = kp.sign(msg, null) catch |err|
        fail("cannot sign {s}: {s}", .{ args[1], @errorName(err) });
    const sig_bytes = sig.toBytes();
    writeHexFile(args[2], sig_bytes, 0o644, true);
}

fn cmdVerify(allocator: std.mem.Allocator, args: []const [:0]u8) void {
    if (args.len != 3) usage();
    const pub_bytes = readHex(32, allocator, args[0], "public key");
    const pub_key = Ed25519.PublicKey.fromBytes(pub_bytes) catch
        fail("invalid public key in {s}", .{args[0]});
    const sig_bytes = readHex(64, allocator, args[2], "signature");
    const sig = Ed25519.Signature.fromBytes(sig_bytes);
    const msg = readFile(allocator, args[1], max_msg_file);
    defer allocator.free(msg);
    sig.verify(msg, pub_key) catch {
        std.debug.print("vdsign: signature verification failed\n", .{});
        std.process.exit(1);
    };
}

pub fn main() void {
    const allocator = std.heap.page_allocator;
    const argv = std.process.argsAlloc(allocator) catch fail("out of memory", .{});
    defer std.process.argsFree(allocator, argv);
    if (argv.len < 2) usage();
    const cmd = argv[1];
    if (std.mem.eql(u8, cmd, "keygen")) {
        cmdKeygen(argv[2..]);
    } else if (std.mem.eql(u8, cmd, "sign")) {
        cmdSign(allocator, argv[2..]);
    } else if (std.mem.eql(u8, cmd, "verify")) {
        cmdVerify(allocator, argv[2..]);
    } else {
        usage();
    }
}
