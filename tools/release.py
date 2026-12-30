"""Offline release review. Never package a directory recursively or follow links."""
import argparse
import hashlib
import io
from pathlib import Path
import posixpath
import re
import stat
import struct
import tempfile
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
NAME = "OpenWrt-HostRouter"
LIST = "tools/public-files.txt"
SKIP = {".git", "build", "dist"}
SCRIPTS = {"openwrt/host-uplink", "openwrt/host-uplink.init",
           "openwrt/install.sh", "openwrt/uninstall.sh"}
RULES = {
    "home directory": r"(?<!\w)[a-z]:[\\/]+(?:users|documents and settings)[\\/]|/(?:home|Users)/[\w.-]+/",
    "email": r"[\w.+-]+@[\w.-]+\.[a-z]{2,}",
    "subscription": r"\b(?:ssr?|vmess|vless|trojan|hysteria2?|hy2|tuic|wireguard|clash|ssconf)://|https?://[^\s\"'<>]+/(?:api/v\d+/client/)?(?:subscribe|subscription|sub)(?:\?|/|$)",
    "credentials in URL": r"https?://[^/\s<>]+@|[?&](?:access_token|token|key|auth|password|secret|uuid|api_key|signature)=",
    "secret literal": r"""(?i)\b(?:password|passwd|secret|access_token|api[_-]?key|token)['"]?\s*[:=]\s*['"][^'"\r\n]{3,}['"]""",
    "key material": r"-----BEGIN (?:[A-Z0-9 ]*PRIVATE KEY|CERTIFICATE)-----|(?:gh[pousr]_|github_pat_|sk-)[\w-]{16,}|AKIA[A-Z0-9]{16}",
    "long encoded value": r"[A-Za-z0-9+/_-]{64,}={0,2}",
    "MAC address": r"(?<![\da-f])(?:[\da-f]{2}[:-]){5}[\da-f]{2}(?![\da-f])",
    "machine identifier": r"\b[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}\b|\bS-1-5-21-\d+-",
}
EXAMPLE_NETS = ("192.168.56.", "192.168.57.", "192.0.2.", "198.51.100.", "203.0.113.")
PUBLIC_HOSTS = {"192.168.56.2", "192.168.56.3", "api.ip.sb", "downloads.openwrt.org",
                "example.org", "flagpedia.net", "github.com", "ipinfo.io", "openwrt.org",
                "schemas.microsoft.com", "site.example", "site7.example", "www.baidu.com",
                "www.google.com", "www.microsoft.com", "www.npmjs.com", "www.qemu.org",
                "www.vmware.com"}
KNOWN_VALUES = {"0.0.0.0", "127.0.0.1", "172.19.0.0", "223.5.5.5", "119.29.29.29",
                "1.0.0.0", "1.7.0.0"}


def require(ok, message):
    if not ok:
        raise SystemExit("BLOCKED: " + message)


def regular(path):
    mode = path.lstat()
    return not path.is_symlink() and not (
        getattr(mode, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
    ) and (stat.S_ISDIR(mode.st_mode) or stat.S_ISREG(mode.st_mode))


def inventory(directory):
    for entry in directory.iterdir():
        require(regular(entry), "unsafe filesystem object")
        if directory == ROOT and entry.name in SKIP:
            continue
        if entry.is_dir():
            yield from inventory(entry)
        else:
            yield entry.relative_to(ROOT).as_posix()


def check_text(name, data, allowed):
    text = data.decode("utf-8-sig")
    require("\0" not in text, "unexpected binary in " + name)
    if name == "src/Desktop/App.manifest":
        # Windows 10 supportedOS constant, not a machine ID.
        text = text.replace("8e0f7a12-bfb3-4fe8-" + "b9a5-48fd50a15a9a", "")
    text = text.replace("00-00-00-" + "00-00-00", "")
    for reason, pattern in RULES.items():
        hit = re.search(pattern, text, re.I | re.M)
        if hit:
            line = text.count("\n", 0, hit.start()) + 1
            require(False, f"{reason} in {name}, line {line} (value withheld)")
    for addr in re.findall(r"(?<![\d.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?!\d)", text):
        require(addr in KNOWN_VALUES or addr.startswith(EXAMPLE_NETS), "unknown address in " + name)
    for host in re.findall(r"https?://([\w.-]+)", text, re.I):
        require(host.lower() in PUBLIC_HOSTS, "unreviewed URL host in " + name)
    if name.startswith("openwrt/"):
        require(b"\r" not in data, "expected LF in " + name)
    if name.endswith(".md"):
        links = re.findall(r'\]\(([^)]+)\)|<img\s+src="([^"]+)"', text)
        for link in links:
            ref = "".join(link).split("#", 1)[0]
            if not ref or ref.startswith("https://"):
                continue
            target = posixpath.normpath(posixpath.join(posixpath.dirname(name), ref))
            require(target in allowed or any(p.startswith(target + "/") for p in allowed),
                    "broken local link in " + name)


def png(buf):
    """Reject comments, EXIF, private chunks, appended content and invalid CRCs."""
    require(buf.startswith(b"\x89PNG\r\n\x1a\n"), "invalid PNG signature")
    pos = 8
    chunks = []
    while pos < len(buf):
        length, kind = struct.unpack_from(">I4s", buf, pos)
        require(kind in (b"IHDR", b"IDAT", b"IEND", b"PLTE", b"tRNS", b"pHYs", b"sRGB", b"gAMA"),
                "unreviewed PNG metadata")
        end = pos + 8 + length
        require(struct.unpack_from(">I", buf, end)[0] == zlib.crc32(buf[pos + 4:end]),
                "PNG checksum failed")
        chunks.append(kind)
        pos = end + 4
        if kind == b"IEND":
            require(length == 0, "invalid PNG end")
            break
    require(pos == len(buf) and chunks[:1] == [b"IHDR"] and chunks[-1:] == [b"IEND"]
            and b"IDAT" in chunks, "unexpected PNG layout")


def resources(name, data):
    if name.endswith(".png"):
        png(data)
        return 1
    if name == "src/Desktop/Router.ico":
        zero, kind, count = struct.unpack_from("<HHH", data)
        require((zero, kind, count) == (0, 1, 9), "unreviewed ICO")
        pos = 6 + 16 * count
        for i in range(count):
            length, offset = struct.unpack_from("<II", data, 14 + i * 16)
            require(offset == pos, "invalid ICO offset")
            png(data[pos:pos + length])
            pos += length
        require(pos == len(data), "unexpected ICO content")
        return count
    if name == "src/Desktop/Flags.dat":
        # BinaryWriter writes two short UTF-8 strings and an Int32 PNG length.
        pos = 0
        codes = set()
        for _ in range(250):
            fields = []
            for pattern in (r"[A-Z]{2}", r"[\u3400-\u9fff、（）-]{1,30}"):
                size = data[pos]
                require(0 < size < 128, "unexpected flag header")
                value = data[pos + 1:pos + 1 + size].decode("utf-8")
                require(re.fullmatch(pattern, value), "unexpected flag label")
                fields.append(value)
                pos += 1 + size
            codes.add(fields[0])
            size, = struct.unpack_from("<I", data, pos)
            pos += 4
            png(data[pos:pos + size])
            pos += size
        require(pos == len(data) and len(codes) == 250, "unexpected flag records")
        return 250
    return 0


def checked_files():
    actual = set(inventory(ROOT))
    require(LIST in actual, "missing allowlist")
    lines = (ROOT / LIST).read_text(encoding="utf-8-sig").splitlines()
    allowed = set(lines)
    require(len(allowed) == len(lines) and allowed == actual,
            f"manifest mismatch ({len(actual - allowed)} extra, {len(allowed - actual)} missing)")
    files = {}
    images = 0
    for name in sorted(allowed):
        require(re.fullmatch(r"[\w./-]+", name, re.ASCII) and ".." not in name, "invalid path")
        data = (ROOT / name).read_bytes()
        count = resources(name, data)
        if not count:
            check_text(name, data, allowed)
        images += count
        files[name] = data
    print(f"PASS: {len(files)} approved files, {images} PNG streams, text checks and local links")
    return files


def archive(files):
    # Fixed metadata, no local names, timestamps, NTFS streams or version-dependent deflate.
    output = io.BytesIO()
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_STORED) as package:
        for name, data in files.items():
            entry = zipfile.ZipInfo(NAME + "/" + name, (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = (stat.S_IFREG | (0o755 if name in SCRIPTS else 0o644)) << 16
            package.writestr(entry, data)
    return output.getvalue()


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("action", choices=("check", "pack", "verify"))
    cli.add_argument("archive", type=Path, nargs="?")
    args = cli.parse_args()
    if (args.action == "verify") != (args.archive is not None):
        cli.error("only verify takes a ZIP path")
    files = checked_files()
    if args.action == "check":
        return
    blob = archive(files)
    path = args.archive
    if args.action == "pack":
        folder = ROOT / "dist"
        folder.mkdir(exist_ok=True)
        require(regular(folder), "invalid output folder")
        path = folder / (NAME + "-source.zip")
        with tempfile.NamedTemporaryFile(dir=folder, delete=False) as tmp:
            tmp.write(blob)
        Path(tmp.name).replace(path)
    require(regular(path) and path.is_file() and path.stat().st_size == len(blob)
            and path.read_bytes() == blob, "archive differs from approved source")
    print("PASS: exact ZIP contents and metadata. SHA-256", hashlib.sha256(blob).hexdigest())


if __name__ == "__main__":
    try:
        main()
    except (UnicodeError, OSError, struct.error, IndexError):
        raise SystemExit("BLOCKED: unreadable file or malformed data (details withheld)") from None
