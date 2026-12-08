#!/bin/sh
# shellcheck shell=bash
# Local verification: static gates, then the device-side paths against a fake device.
#
#   sh tests/verify.sh
#
# The device sections need out/pi_natives.android-arm64.node (run `./dev/omp-termux-dev build <version>` first);
# without it they are skipped, while the plain-machine and build-half sections above still run. Every section
# runs under `env -i` with its own HOME/TMPDIR/PREFIX/XDG_*; the device ones stub bun/curl and force device mode
# with TERMUX_VERSION. The stubs answer every URL on the tool's egress allowlist, so the run never reaches the
# network. Every path that may be removed is a hard-coded /tmp path and asserted below.
set -u
R=$(cd "$(dirname "$0")/.." && pwd)
[ -n "$R" ] && [ -f "$R/bin/omp-termux" ] || { echo "verify: cannot locate the repository; refusing to run" >&2; exit 1; }
# Some shells ship coreutils as builtins whose `env -i` silently does nothing; every section below needs the real
# binary. `type -P` names the external file even when the shell shadows it (a bare name means there is none).
ENV_BIN=$(type -P env 2>/dev/null || true)
case "$ENV_BIN" in /*) env() { "$ENV_BIN" "$@"; } ;; esac
fails=0
skips=0
ok() { printf '  ok   %s\n' "$1"; }
no() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (got [$2] want [$3])"; fi; }
nonzero() { [ "$1" -ne 0 ] && echo non0 || echo zero; }
# Progress and warnings live on stderr (`==> ...`, `warning: ...`, the optional `  hint: ...`, and the PATH advice's
# `PATH: ...` plus its indented command); results and tables live on stdout. Blank lines are allowed because the
# PATH advice separates itself that way.
stderr_clean() { ! grep -qvE '^$|^(==> |warning:|  hint: |PATH: |  (export|fish_add_path) )' "$1"; }
stdout_clean() { ! grep -qE '^(==> |warning:)' "$1"; }

echo "== static gates"
command -v python3 >/dev/null 2>&1 || { echo "verify: python3 is required" >&2; exit 1; }
bash -n "$R/bin/omp-termux" && ok "bash -n bin/omp-termux" || no "bash -n bin/omp-termux"
bash -n "$R/dev/omp-termux-dev" && ok "bash -n dev/omp-termux-dev" || no "bash -n dev/omp-termux-dev"
sh -n "$R/install.sh" && ok "sh -n install.sh" || no "sh -n install.sh"
command -v shellcheck >/dev/null 2>&1 || { echo "verify: shellcheck is required (install it first)" >&2; exit 1; }
shellcheck -S warning "$R/bin/omp-termux" "$R/dev/omp-termux-dev" "$R/install.sh" "$R/tests/verify.sh" &&
	ok "shellcheck -S warning" || no "shellcheck -S warning"
if python3 -c 'import yaml' 2>/dev/null; then
	python3 -c "import yaml,pathlib;yaml.safe_load(pathlib.Path('$R/.github/workflows/build.yml').read_text())" &&
		ok "CI YAML parses" || no "CI YAML does not parse"
else
	echo "  (skip: PyYAML not installed, CI YAML not parsed)"
	skips=$((skips + 1))
fi
bash "$R/bin/omp-termux" bogus >/dev/null 2>&1; chk "unknown verb exits 1" "$?" "1"
bash "$R/bin/omp-termux" install --help >/dev/null 2>&1; chk "install --help refused" "$?" "1"
bash "$R/bin/omp-termux" verify --help >/dev/null 2>&1; chk "verify --help refused" "$?" "1"
bash "$R/bin/omp-termux" status --json >/dev/null 2>&1; chk "status --json refused" "$?" "1"
env -i TERMUX_VERSION=0.118 HOME=/tmp PATH="/usr/local/bin:/usr/bin:/bin" \
	bash "$R/dev/omp-termux-dev" status --json >/dev/null 2>&1
chk "build half: status --json refused" "$?" "1"

# Every URL the scripts can reach is on the privacy allowlist: this repository's raw tree and releases, bun's
# Android zip, upstream's clone and releases, and the PR diff the build half applies.
REPO_SLUG="$(sed -n 's/^REPO="\${OMP_TERMUX_REPO:-\([^}]*\)}".*/\1/p' "$R/bin/omp-termux" | head -n1)"
UP_SLUG="$(sed -n 's/^UPSTREAM_REPO="\([^"]*\)".*/\1/p' "$R/bin/omp-termux" | head -n1)"
urls="$(grep -hoE 'https?://[^"'"'"' ]+' "$R/bin/omp-termux" "$R/dev/omp-termux-dev" "$R/install.sh" | sort -u)"
nurl=0
egress_bad=0
for u in $urls; do
	nurl=$((nurl + 1))
	case "$u" in
		https://raw.githubusercontent.com/*) ;;
		https://github.com/oven-sh/bun/*) ;;
		"https://github.com/$REPO_SLUG/"*) ;;
		'https://github.com/$REPO/'*) ;;
		"https://github.com/$UP_SLUG"*) ;;
		'https://github.com/$UPSTREAM_REPO'*) ;;
		"https://patch-diff.githubusercontent.com/raw/$UP_SLUG/"*) ;;
		'https://patch-diff.githubusercontent.com/raw/$UPSTREAM_REPO/'*) ;;
		*)
			no "egress: $u is not on the allowlist"
			egress_bad=1
			;;
	esac
done
if [ "$nurl" -eq 0 ]; then
	no "egress: no URL found in the scripts"
elif [ "$egress_bad" -eq 0 ]; then
	ok "egress: $nurl URL(s), all on the allowlist"
fi
grep -qE '(ssh|scp)://' "$R/bin/omp-termux" "$R/dev/omp-termux-dev" "$R/install.sh" &&
	no "egress: the device target is written as a URL" || ok "egress: the device target is not a URL"


echo "== a plain machine: the tool runs and reports nothing installed"
TW=/tmp/vws; FSW=/tmp/vwsbin
case "$TW$FSW" in /tmp/*) ;; *) echo "verify: refusing to touch $TW$FSW" >&2; exit 1 ;; esac
rm -rf "$TW" "$FSW"
mkdir -p "$TW/.config" "$TW/tmp" "$FSW"
printf '#!/bin/sh\nexit 0\n' >"$FSW/bun"
printf '#!/bin/sh\necho "BUG $*" >>/tmp/vcurl-plain.log\necho "verify: unexpected network access: $*" >&2\nexit 22\n' >"$FSW/curl"
chmod +x "$FSW"/*
: >/tmp/vcurl-plain.log
ws() {
	env -i HOME="$TW" TMPDIR="$TW/tmp" XDG_CONFIG_HOME="$TW/.config" XDG_CACHE_HOME="$TW/.cache" \
		OMP_TERMUX_NO_UPDATE_CHECK=1 PATH="$FSW:/usr/bin:/bin" bash "$R/bin/omp-termux" "$@" >/tmp/vws.log 2>&1
}
ws help; chk "plain machine: help exits 0" "$?" "0"
# The tool has no mode: it reports the pi-natives of whatever machine runs it, and there are none here.
ws status; chk "status exits 0 with nothing installed" "$?" "0"
grep -Eq "^tool +omp-termux v[0-9.]+ \([0-9a-f]{12}\)$" /tmp/vws.log && ok "status reports this copy's version" ||
	no "status does not report the running copy's version"
grep -Fq "tool  $R/bin/omp-termux" /tmp/vws.log && ok "status names the running copy" ||
	no "status does not name the running copy"
grep -Eq "^ *omp +none$" /tmp/vws.log && ok "status reports no omp" || no "status hides the missing omp"
ws doctor; chk "doctor exits 0 anywhere" "$?" "0"
grep -Eq '^termux +not detected' /tmp/vws.log && ok "doctor reports what it sees" || no "doctor reports nothing"
ws verify; chk "verify with no pi-natives exits !=0" "$(nonzero $?)" "non0"
grep -q 'no @oh-my-pi/pi-natives on this machine' /tmp/vws.log && ok "verify says what is missing" ||
	{ no "verify does not name what is missing"; tail -1 /tmp/vws.log | sed 's|^|       |'; }
grep -q 'omp-termux: error: no @oh-my-pi/pi-natives on this machine' /tmp/vws.log &&
	ok "verify reports the failure on stderr" || no "verify does not use the error prefix"
ws build 18.3.4; chk "build is not a tool verb" "$(nonzero $?)" "non0"
grep -q 'unknown verb: build' /tmp/vws.log && ok "build: the tool says so" || no "build: the tool is quiet"
# The tool puts its own copy in place while installing an addon; that copy is what uninstall-self removes.
mkdir -p "$TW/.local/opt/omp-termux/bin" "$TW/.local/bin"
cp "$R/bin/omp-termux" "$TW/.local/opt/omp-termux/bin/omp-termux"
ln -s "$TW/.local/opt/omp-termux/bin/omp-termux" "$TW/.local/bin/omp-termux"
ws uninstall-self; chk "uninstall-self exits 0 anywhere" "$?" "0"
chk "uninstall-self removes the copy and the link" \
	"$({ [ -e "$TW/.local/opt/omp-termux" ] || [ -e "$TW/.local/bin/omp-termux" ]; } && echo exists || echo gone)" "gone"
chk "plain machine: no network access" "$(grep -c '^BUG ' /tmp/vcurl-plain.log 2>/dev/null || true)" "0"

echo "== the build half: its own list of verbs, and it names itself"
wsd() {
	env -i HOME="$TW" TMPDIR="$TW/tmp" XDG_CONFIG_HOME="$TW/.config" XDG_CACHE_HOME="$TW/.cache" \
		PATH="$FSW:/usr/bin:/bin" bash "$R/dev/omp-termux-dev" "$@" >/tmp/vwsd.log 2>&1
}
wsd help; chk "build half help exits 0" "$?" "0"
grep -q 'omp-termux-dev build \[version\]' /tmp/vwsd.log && ok "build half lists its verbs" || no "build half lists no verbs"
wsd bogus; chk "build half rejects an unknown verb" "$(nonzero $?)" "non0"
wsd build --oops; chk "build half rejects an option-looking argument" "$(nonzero $?)" "non0"
grep -q "run 'omp-termux-dev help'" /tmp/vwsd.log && ok "build half names itself in the hint" || no "build half names the tool"
for v in install status verify device; do
	env -i TERMUX_VERSION=0.118 HOME="$TW" TMPDIR="$TW/tmp" XDG_CONFIG_HOME="$TW/.config" \
		PATH="$FSW:/usr/bin:/bin" bash "$R/dev/omp-termux-dev" "$v" >/tmp/vwsd.log 2>&1
	chk "device mode: $v refuses" "$(nonzero $?)" "non0"
	grep -q 'drives the target device over ssh' /tmp/vwsd.log || no "device mode: $v silent"
done

if [ ! -f "$R/out/pi_natives.android-arm64.node" ]; then
	echo "== skipping the device sections (no out/pi_natives.android-arm64.node; run ./dev/omp-termux-dev build <version> first)"
	echo
	rm -rf "$TW" "$FSW" /tmp/vws.log /tmp/vwsd.log /tmp/vcurl-plain.log
	echo "failures: $fails"
	[ "$skips" -eq 0 ] || echo "skipped: $skips"
	exit "$fails"
fi

REAL_CURL="$(command -v curl || true)"
REAL_SH="$(command -v sh || true)"
[ -n "$REAL_SH" ] || { echo "verify: sh is required" >&2; exit 1; }
[ -n "$REAL_CURL" ] || { echo "verify: curl is required" >&2; exit 1; }
REAL_BUN="$(command -v bun || true)"

# The fixtures follow the artifact in out/: the release it reports must equal the package version it is
# installed into, and the bumped versions keep the digit count so that release can be rewritten in place.
ART="$R/out/pi_natives.android-arm64.node"
V0="$(grep -ao 'PI_NATIVES_VERSION_STAMP:[-0-9A-Za-z._]*' "$ART" | head -1 | sed 's/^PI_NATIVES_VERSION_STAMP://')"
ID="PI_NATIVES_VERSION_STAMP:"
if [ -z "$V0" ]; then
	ID="__piNativesV"
	V0="$(grep -ao '__piNativesV[0-9A-Za-z_]*' "$ART" | head -1 | sed 's/^__piNativesV//; s/_/./g')"
fi
[ -n "$V0" ] || { echo "verify: out/pi_natives.android-arm64.node reports no release" >&2; exit 1; }
bump_version() { # $1 = version, $2 = how many releases ahead of it
	local major minor patch n
	major="${1%%.*}"; minor="${1#*.}"; minor="${minor%%.*}"; patch="${1##*.}"
	n=$((patch + $2))
	while [ "$n" -gt 9 ]; do minor=$((minor + 1)); n=$((n - 10)); done
	printf '%s.%s.%s' "$major" "$minor" "$n"
}
V1="$(bump_version "$V0" 1)"; V2="$(bump_version "$V0" 2)"
release_id() { # $1 = version -> the byte string the artifact records it in
	if [ "$ID" = "__piNativesV" ]; then
		printf '__piNativesV%s' "$(printf '%s' "$1" | tr . _)"
	else
		printf 'PI_NATIVES_VERSION_STAMP:%s' "$1"
	fi
}
S0="$(release_id "$V0")"
S1="$(release_id "$V1")"
S2="$(release_id "$V2")"

pkg_json() { printf '{"name":"@oh-my-pi/pi-natives","version":"%s"}' "$1"; }

fake_tools() { # $1 = directory; the coreutils the tool needs, with no host `omp` on the resulting PATH
	local t p
	mkdir -p "$1"
	for t in bash sh env sed grep head tail cut tr sort uniq find du df awk uname readlink dirname basename \
		mkdir rmdir rm cp mv ln chmod cat date sha256sum mktemp install unzip python3 mount unshare; do
		p="$(type -P "$t" 2>/dev/null || true)"
		case "$p" in /*) ;; *) p="$(command -v "$t" 2>/dev/null || true)" ;; esac
		case "$p" in /*) ln -sf "$p" "$1/$t" ;; esac
	done
}

# $1 = where to write it, $2 = the newest upstream release it answers, $3 = this repository's release
fake_curl() {
	{
		printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"/tmp/v-curl.log"\ncase "$*" in\n'
		printf '*github.com/can1357/oh-my-pi/releases/latest*) echo "location: https://github.com/can1357/oh-my-pi/releases/tag/v%s"; exit 0 ;;\n' "$2"
		printf '*omp-termux/releases/latest*) echo "location: https://github.com/hmeqo/omp-termux/releases/tag/omp-%s"; exit 0 ;;\n' "$3"
		printf 'esac\ncase "$*" in\n'
		printf '*example.invalid/missing*) echo "404 https://example.invalid/missing/pi_natives.android-arm64.node"; exit 22 ;;\n'
		printf '*example.invalid/denied*) echo "403 https://example.invalid/denied/pi_natives.android-arm64.node"; exit 22 ;;\n'
		printf '*example.invalid*) echo "504 https://example.invalid/r/pi_natives.android-arm64.node"; exit 22 ;;\n'
		printf 'esac\n'
		printf 'case "$*" in *file://*) exec %s "$@" ;; esac\n' "$REAL_CURL"
		printf 'echo "fake curl: unexpected URL: $*" >&2; exit 22\n'
	} >"$1"
	chmod +x "$1"
}

echo "== device smoke (isolated HOME + TERMUX_VERSION, stubbed curl/bun)"
T=/tmp/vdev; FB=/tmp/vbin; RAW=/tmp/vraw; R19=/tmp/vrel19; R20=/tmp/vrel20; LOG=/tmp/v-bun.log; CURL_LOG=/tmp/v-curl.log
for d in "$T" "$FB" "$RAW" "$R19" "$R20" "$LOG" "$CURL_LOG"; do
	case "$d" in /tmp/*) ;; *) echo "verify: refusing to touch $d" >&2; exit 1 ;; esac
done
rm -rf "$T" "$FB" "$RAW" "$R19" "$R20" "$LOG" "$CURL_LOG"
mkdir -p "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V0@@@1/native" "$T/usr/bin" "$T/tmp" "$FB" "$RAW/bin" "$R19" "$R20" "$T/.config"
fake_tools "$FB/tools"
pkg_json "$V0" >"$T/.bun/install/cache/@oh-my-pi/pi-natives@$V0@@@1/package.json"
cp "$R/out/pi_natives.android-arm64.node" "$R19/"
# $R19 serves the artifact as built. $R20 serves the same bytes with $V1 recorded the pre-stamp way (a
# __piNativesV<major>_<minor>_<patch> napi name, no stamp), so both identities the tool reads stay covered by
# the cases below — those are also what a release published before the stamp looks like.
LEGACY1="__piNativesV$(printf '%s' "$V1" | tr . _)"
python3 - <<PY
import pathlib
source = pathlib.Path("$R19/pi_natives.android-arm64.node").read_bytes()
if b"$ID" == b"__piNativesV" or source.count(b"$S0") != 1:
	pathlib.Path("$R20/pi_natives.android-arm64.node").write_bytes(source.replace(b"$S0", b"$S1"))
else:
	magic, legacy = b"$ID", b"$LEGACY1"
	assert source.count(magic) == 1
	at = source.index(magic)
	out = bytearray(source)
	out[at:at + len(magic) + len(legacy)] = bytes(len(magic)) + legacy
	assert out.count(legacy) == 1 and out.count(magic) == 0
	pathlib.Path("$R20/pi_natives.android-arm64.node").write_bytes(bytes(out))
PY
cp "$R/bin/omp-termux" "$RAW/bin/omp-termux"
fake_curl "$FB/curl" "$V1" "$V0"   # upstream is one ahead; this repository has published $V0, which $R19 serves
cat >"$FB/bun" <<EOS
#!/bin/sh
VF="$T/bun-version"
echo "bun \$* BUN_INSTALL=\${BUN_INSTALL:-unset}" >>"$LOG"
case "\$1" in
	--version) cat "\$VF" 2>/dev/null || echo 1.4.4; exit 0 ;;
	upgrade) echo 1.4.4 >"\$VF"; exit 0 ;;
esac
case "\${2:-}" in
	*/native/index.js)
		d="\${2%/native/index.js}"
		# $T/bunfail models "addon present but does not load"; an empty directory cannot load either.
		if [ -f "$T/bunfail" ] || [ ! -f "\$d/native/pi_natives.android-arm64.node" ]; then
			echo "cannot load the addon" >&2; exit 1
		fi
		# $T/bunload models a loaded addon whose exports drifted from the tool's list.
		if [ -f "$T/bunload" ]; then
			echo "android-arm64|17|missing|EditSession"; exit 0
		fi
		echo "android-arm64|17|ok|"; exit 0
		;;
esac
if [ "\$1" = install ] && [ "\$2" = -g ] && [ -z "\${FAKE_BUN_NO_PROVISION:-}" ]; then
	v="\${3#@oh-my-pi/pi-coding-agent@}"
	root="\${BUN_INSTALL:-$T/.bun}"
	p="\$root/install/cache/@oh-my-pi/pi-natives@\$v@@@1"
	mkdir -p "\$p/native"
	echo "{\\"name\\":\\"@oh-my-pi/pi-natives\\",\\"version\\":\\"\$v\\"}" >"\$p/package.json"
	# A device that already carries bun's global layout gets it rewritten at the version asked for; one
	# modelled without a global tree keeps the cache-only behaviour above.
	if [ -d "\$root/install/global/node_modules/@oh-my-pi" ]; then
		for pkg in pi-coding-agent pi-natives; do
			g="\$root/install/global/node_modules/@oh-my-pi/\$pkg"
			mkdir -p "\$g/native"
			echo "{\\"name\\":\\"@oh-my-pi/\$pkg\\",\\"version\\":\\"\$v\\"}" >"\$g/package.json"
		done
	fi
	# Real bun links the package's bin entry into <root>/bin; omp itself and the smoke test need that copy.
	mkdir -p "\$root/bin"
	printf '#!/bin/sh\n[ -f "%s/ompfail" ] && exit 1\necho "omp \$*"\n' "$T" >"\$root/bin/omp"
	chmod +x "\$root/bin/omp"
fi
if [ "\$1" = remove ] && [ "\$2" = -g ]; then
	root="\${BUN_INSTALL:-$T/.bun}"
	manifest="\$root/install/global/package.json"
	if [ -f "\$manifest" ]; then
		python3 -c 'import json,sys; p,n=sys.argv[1],sys.argv[2]; d=json.load(open(p)); d.get("dependencies",{}).pop(n,None); json.dump(d,open(p,"w"))' "\$manifest" "\$3" || exit 1
	fi
	exit 0
fi
exit 0
EOS
chmod +x "$FB"/*
env -i HOME="$T" TMPDIR="$T/tmp" PREFIX="$T/usr" XDG_CONFIG_HOME="$T/.config" XDG_CACHE_HOME="$T/.cache" \
	TERMUX_VERSION=0.118 PATH="$FB/tools:$FB" \
	OMP_TERMUX_RAW_BASE="file://$RAW" OMP_TERMUX_RELEASE_BASE="file://$R19" sh "$R/install.sh" >/tmp/v1.log 2>&1
chk "bootstrap: install.sh exits 0" "$?" "0"
P="$T/.bun/install/cache/@oh-my-pi/pi-natives@$V0@@@1"; TOOL="$T/usr/bin/omp-termux"
chk "bootstrap: addon in place" "$(ls "$P/native" | tr '\n' ' ')" "pi_natives.android-arm64.node "
chk "bootstrap: tool persisted" "$([ -f "$T/.local/opt/omp-termux/bin/omp-termux" ] && echo yes)" "yes"
chk "symlink lands in \$PREFIX/bin" "$(readlink "$T/usr/bin/omp-termux")" "$T/.local/opt/omp-termux/bin/omp-termux"
chk "bootstrap: scratch removed" "$(ls -A "$T/tmp" | wc -l)" "0"
chk "bootstrap: provisions omp" "$(grep -c "install -g @oh-my-pi/pi-coding-agent@$V0" "$LOG" 2>/dev/null || true)" "1"

# install.sh checks its prerequisites before fetching anything, so a PATH without bash must fail on that
# (and never get as far as curl).
PATH="$FB" "$REAL_SH" "$R/install.sh" >/tmp/v7.log 2>&1
chk "bootstrap: without bash exits !=0" "$(nonzero $?)" "non0"
grep -q 'install: error: bash is required' /tmp/v7.log && ok "bootstrap: says bash is required" || no "bootstrap: silent about bash"

CACHE="$T/.local/opt/omp-termux/cache/self-update"
GLOBAL="$T/.bun/install/global/node_modules/@oh-my-pi"   # bun's global tree in the fake device
dev() { # $1 = release base, $2 = verb, $3 = argument, $4 = OMP_TERMUX_NO_UPDATE_CHECK
	# env -i: a developer's exported BUN_INSTALL/NPM_CONFIG_PREFIX/OMP_TERMUX_* must not reach the fake device;
	# ${3:+"$3"} passes no argument at all when there is none.
	env -i HOME="$T" TMPDIR="$T/tmp" PREFIX="$T/usr" XDG_CONFIG_HOME="$T/.config" XDG_CACHE_HOME="$T/.cache" \
		TERMUX_VERSION=0.118 PATH="$FB/tools:$FB" OMP_TERMUX_RAW_BASE="file://$RAW" \
		OMP_TERMUX_RELEASE_BASE="$1" ${4:+OMP_TERMUX_NO_UPDATE_CHECK=$4} \
		"$TOOL" "${2:-install}" ${3:+"$3"}
}

# The fake device now carries a global CLI too, as a bun -g install leaves it; status and verify have an omp to
# report from here on.
mkdir -p "$GLOBAL/pi-coding-agent"
pkg_json "$V0" >"$GLOBAL/pi-coding-agent/package.json"

echo "== status and verify: the tables are on stdout, progress is on stderr"
dev "file://$R19" status >/tmp/vstatus-out.log 2>/tmp/vstatus-err.log
chk "status separation: exits 0" "$?" "0"
grep -Eq "^tool +omp-termux v[0-9.]+ \([0-9a-f]{12}\)$" /tmp/vstatus-out.log &&
	ok "status: the tool row is on stdout" || no "status: no tool row on stdout"
grep -Eq "^omp +$V0$" /tmp/vstatus-out.log && ok "status: the omp row is on stdout" || no "status: no omp row"
grep -Eq "^addon +$V0 +[^ ]+ +loaded$" /tmp/vstatus-out.log &&
	ok "status: the loaded addon row is on stdout" || no "status: no loaded addon row"
dev "file://$R19" doctor >/tmp/vdoctor.log 2>&1
chk "doctor exits 0" "$?" "0"
grep -Eq "^path +$T/.bun/bin not on PATH$" /tmp/vdoctor.log && ok "doctor names bun's bin" ||
	{ no "doctor does not name bun's bin"; tail -3 /tmp/vdoctor.log | sed 's|^|       |'; }
grep -Eq "^path +$T/usr/bin not on PATH$" /tmp/vdoctor.log && ok "doctor names the link dir" || no "doctor does not name the link dir"
chk "doctor: no ok row while something is missing" "$(grep -Ec '^path +ok$' /tmp/vdoctor.log)" "0"
grep -Eq '^paths +bun +~/\.bun$' /tmp/vstatus-out.log && ok "status: paths collapse \$HOME to ~" ||
	no "status: paths are not collapsed"
grep -Eq '^ +omp +~/\.bun/bin/omp$' /tmp/vstatus-out.log && ok "status: names the omp it found" ||
	no "status: hides the omp path"
stderr_clean /tmp/vstatus-err.log && ok "status: stderr only carries progress and warnings" ||
	{ no "status: an unexpected line is on stderr"; sed 's|^|       |' /tmp/vstatus-err.log; }
stdout_clean /tmp/vstatus-out.log && ok "status: stdout carries no progress" || no "status: progress leaked to stdout"

dev "file://$R19" verify >/tmp/vverify-out.log 2>/tmp/vverify-err.log
chk "verify separation: exits 0" "$?" "0"
grep -Eq "^addon +$V0 +android-arm64 +[0-9]+ exports +ok \(loaded\)$" /tmp/vverify-out.log &&
	ok "verify: the loaded row is on stdout" || no "verify: no loaded row"
grep -Eq "^omp +$V0 +starts +ok$" /tmp/vverify-out.log && ok "verify: the omp smoke test is on stdout" ||
	no "verify: no omp row"
chk "verify: the ok result is the last stdout line" "$(tail -n1 /tmp/vverify-out.log)" "omp-termux: verify ok"
stderr_clean /tmp/vverify-err.log && ok "verify: stderr only carries progress and warnings" ||
	{ no "verify: an unexpected line is on stderr"; sed 's|^|       |' /tmp/vverify-err.log; }
stdout_clean /tmp/vverify-out.log && ok "verify: stdout carries no progress" || no "verify: progress leaked to stdout"

env -i HOME="$T" TMPDIR="$T/tmp" PREFIX="$T/usr" XDG_CONFIG_HOME="$T/.config" XDG_CACHE_HOME="$T/.cache" \
	TERMUX_VERSION=0.118 PATH="$FB/tools:$FB" OMP_TERMUX_RAW_BASE="file://$RAW" OMP_TERMUX_RELEASE_BASE="file://$R19" \
	OMP_TERMUX_VERBOSE=1 "$TOOL" verify >/tmp/vverbose.log 2>&1
chk "verbose verify: exits 0" "$?" "0"
grep -Eq "^addon +$V0 +android-arm64 +[0-9]+ exports +ok \(loaded\)$" /tmp/vverbose.log &&
	ok "verbose verify: export counts are printed" || no "verbose verify: no export counts"

: >"$T/bunfail"
dev "file://$R19" verify >/tmp/vverifyfail.log 2>&1
chk "verify failure: exits !=0" "$(nonzero $?)" "non0"
grep -q 'the addon the device loads does not load' /tmp/vverifyfail.log &&
	ok "verify failure: names the loaded addon" || { no "verify failure: silent about the addon"; tail -3 /tmp/vverifyfail.log | sed 's|^|       |'; }
grep -q 'omp-termux: error: verification failed' /tmp/vverifyfail.log &&
	ok "verify failure: ends with the error" || no "verify failure: no error line"
rm -f "$T/bunfail"

# Upstream renames native exports between releases: a loaded addon missing one is advice, not a failed load.
: >"$T/bunload"
mkdir -p "$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.2@@@1/native"
pkg_json "0.0.2" >"$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.2@@@1/package.json"
cp "$R/out/pi_natives.android-arm64.node" "$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.2@@@1/native/"
dev "file://$R19" verify >/tmp/vdrift-out.log 2>/tmp/vdrift-err.log
chk "export drift: still exits 0" "$?" "0"
grep -Eq "^addon +$V0 +android-arm64 +17 exports +missing: EditSession$" /tmp/vdrift-out.log &&
	ok "export drift: the loaded row says missing" ||
	{ no "export drift: no missing row"; tail -3 /tmp/vdrift-out.log | sed 's|^|       |'; }
grep -q 'the addon at .* is missing native exports: EditSession' /tmp/vdrift-err.log &&
	ok "export drift: the warning is on stderr" || no "export drift: warning in the wrong stream"
grep -Eq '^addon +0\.0\.2 +missing: EditSession$' /tmp/vdrift-out.log &&
	ok "export drift: a drifting leftover is named" || no "export drift: leftover drift silent"
dev "file://$R19" install >/tmp/vdrift-install.log 2>&1
chk "install with drift: exits 0" "$?" "0"
grep -q 'is missing native exports: EditSession' /tmp/vdrift-install.log &&
	ok "install with drift: the warning survives the quiet check" || no "install with drift: warning dropped"
rm -f "$T/bunload"
rm -rf "$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.2@@@1"

mkdir -p "$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.1@@@1/native"
pkg_json "0.0.1" >"$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.1@@@1/package.json"
dev "file://$R19" verify >/tmp/vleftover.log 2>&1
chk "leftover failure: the run still exits 0" "$?" "0"
grep -q 'a leftover addon at .* does not load' /tmp/vleftover.log &&
	ok "leftover failure: warned, not fatal" || { no "leftover failure: no warning"; tail -3 /tmp/vleftover.log | sed 's|^|       |'; }
grep -Eq '^addon +0\.0\.1 +failed$' /tmp/vleftover.log && ok "leftover failure: the row says failed" ||
	no "leftover failure: no failed row"
rm -rf "$T/.bun/install/cache/@oh-my-pi/pi-natives@0.0.1@@@1"

echo "== scratch: two verifies run at once, and a stale run directory is reclaimed"
dev "file://$R19" verify >/tmp/vpar1.log 2>&1 & par1=$!
dev "file://$R19" verify >/tmp/vpar2.log 2>&1 & par2=$!
wait "$par1"; rc1=$?
wait "$par2"; rc2=$?
chk "parallel verify: the first run exits 0" "$rc1" "0"
chk "parallel verify: the second run exits 0" "$rc2" "0"
grep -q '^omp-termux: verify ok$' /tmp/vpar1.log && grep -q '^omp-termux: verify ok$' /tmp/vpar2.log &&
	ok "parallel verify: both report ok" || no "parallel verify: a run did not report ok"
chk "parallel verify: leaves no scratch root behind" \
	"$([ -d "$T/.cache/omp-termux" ] && echo present || echo gone)" "gone"

sh -c 'exit 0' & deadpid=$!
wait "$deadpid"
sleep 300 & livepid=$!
mkdir -p "$T/.cache/omp-termux/run.$deadpid" "$T/.cache/omp-termux/run.$livepid"
printf x >"$T/.cache/omp-termux/run.$deadpid/marker"
dev "file://$R19" verify >/tmp/vreap.log 2>&1
chk "scratch reaping: the verify run exits 0" "$?" "0"
chk "scratch reaping: a dead run.<pid> is removed" \
	"$([ -d "$T/.cache/omp-termux/run.$deadpid" ] && echo kept || echo gone)" "gone"
chk "scratch reaping: a live run.<pid> is kept" \
	"$([ -d "$T/.cache/omp-termux/run.$livepid" ] && echo kept || echo gone)" "kept"
kill "$livepid" 2>/dev/null || true
wait "$livepid" 2>/dev/null || true
rm -rf "$T/.cache/omp-termux/run.$livepid"
rmdir "$T/.cache/omp-termux" 2>/dev/null || true

: >"$LOG"; rm -f "$CACHE"
dev "file://$R19" install >/tmp/v2.log 2>&1; chk "install (no argument) exits 0" "$?" "0"
chk "install (no argument) leaves omp alone" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"
grep -q 'nothing to do' /tmp/v2.log && ok "install (no argument): already at the published version" ||
	{ no "install (no argument) does not say nothing to do"; tail -3 /tmp/v2.log | sed 's|^|       |'; }
chk "install (no argument): does not re-link an existing link" "$(grep -c 'linked ' /tmp/v2.log)" "0"
chk "install (no argument): hints the tool's link dir" "$(grep -c "PATH: $T/usr/bin is not on your PATH" /tmp/v2.log)" "1"
chk "install (no argument): hints bun's bin dir" "$(grep -c "PATH: $T/.bun/bin is not on your PATH" /tmp/v2.log)" "1"
awk '/^omp-termux: nothing to do/{r=NR} /^PATH:/{if(!h)h=NR} END{exit !(r && h && h>r)}' /tmp/v2.log &&
	ok "install (no argument): the PATH advice comes after the result" || no "install (no argument): advice precedes the result"
dev "file://$R19" install >/tmp/v2-out.log 2>/tmp/v2-err.log
chk "install (no argument): the result is on stdout" "$(grep -c '^omp-termux: nothing to do' /tmp/v2-out.log)" "1"
stderr_clean /tmp/v2-err.log && ok "install: stderr only carries documented shapes" ||
	{ no "install: an unexpected line is on stderr"; sed 's|^|       |' /tmp/v2-err.log; }
stdout_clean /tmp/v2-out.log && ok "install: the advice stays off stdout" || no "install: advice leaked to stdout"

# The ask needs a terminal of its own; with none, nothing is written and the commands are still printed.
env -i HOME="$T" TMPDIR="$T/tmp" PREFIX="$T/usr" XDG_CONFIG_HOME="$T/.config" XDG_CACHE_HOME="$T/.cache" \
	TERMUX_VERSION=0.118 PATH="$FB/tools:$FB" SHELL=/bin/bash OMP_TERMUX_ASK_PATH=1 \
	OMP_TERMUX_RAW_BASE="file://$RAW" OMP_TERMUX_RELEASE_BASE="file://$R19" "$TOOL" install >/tmp/vask.log 2>&1
chk "ask without a tty: exits 0" "$?" "0"
chk "ask without a tty: writes no rc file" "$([ -e "$T/.bashrc" ] && echo present || echo gone)" "gone"
grep -q 'is not on your PATH' /tmp/vask.log && ok "ask without a tty: still prints the command" ||
	no "ask without a tty: silent"
chk "ask without a tty: never prompts" "$(grep -c 'Add to .*\[Y/n\]' /tmp/vask.log)" "0"

# Every prompt path runs end to end under a real terminal: install.sh, the tty gate, fd 3 and the rc write.
if command -v script >/dev/null 2>&1; then
	pty() { # $1 = HOME, $2 = the answer ("" = Enter, "none" = no input), $3 = log, $4 = command
		local cmd
		mkdir -p "$1/tmp"
		cmd="env -i HOME=$1 BUN_INSTALL=$T/.bun TMPDIR=$1/tmp PREFIX=$T/usr TERMUX_VERSION=0.118 \
			PATH=$FB/tools:$FB SHELL=/bin/bash OMP_TERMUX_RAW_BASE=file://$RAW \
			OMP_TERMUX_RELEASE_BASE=file://$R19 $4"
		if [ "$2" = none ]; then
			script -qec "$cmd" /dev/null </dev/null >"$3" 2>&1
		else
			printf '%s\n' "$2" | script -qec "$cmd" /dev/null >"$3" 2>&1
		fi
	}
	pty "$T/pty" y /tmp/vpty.log "sh $R/install.sh"
	chk "bootstrap under a pty: exits 0" "$?" "0"
	grep -q 'Add to .*\.bashrc? \[Y/n\]' /tmp/vpty.log && ok "bootstrap under a pty: asks" ||
		{ no "bootstrap under a pty: does not ask"; sed 's|^|       |' /tmp/vpty.log; }
	chk "bootstrap under a pty: one block" "$(grep -c '# omp-termux: PATH' "$T/pty/.bashrc" 2>/dev/null || true)" "1"
	chk "bootstrap under a pty: the block names bun's bin" \
		"$(grep -c "^export PATH=\"$T/.bun/bin:\\\$PATH\"$" "$T/pty/.bashrc" 2>/dev/null || true)" "1"
	chk "bootstrap under a pty: the block names the link dir" \
		"$(grep -c "^export PATH=\"$T/usr/bin:\\\$PATH\"$" "$T/pty/.bashrc" 2>/dev/null || true)" "1"

	pty "$T/pty-enter" "" /tmp/vpty-enter.log "sh $R/install.sh"
	chk "pty prompt: Enter takes the default" "$(grep -c '# omp-termux: PATH' "$T/pty-enter/.bashrc" 2>/dev/null || true)" "1"

	mkdir -p "$T/pty-ro"
	: >"$T/pty-ro/.bashrc"
	chmod 444 "$T/pty-ro/.bashrc"
	pty "$T/pty-ro" y /tmp/vpty-ro.log "sh $R/install.sh"
	chk "pty prompt: an unwritable rc does not fail the run" "$?" "0"
	grep -q 'cannot write' /tmp/vpty-ro.log && ok "pty prompt: warns about the unwritable rc" ||
		no "pty prompt: silent about the unwritable rc"
	chk "pty prompt: leaves the rc alone" "$(grep -c '# omp-termux: PATH' "$T/pty-ro/.bashrc")" "0"
	chmod 644 "$T/pty-ro/.bashrc"

	pty "$T/pty" none /tmp/vpty-again.log "sh $R/install.sh"
	chk "pty again: exits 0" "$?" "0"
	chk "pty again: no second prompt" "$(grep -c 'Add to ' /tmp/vpty-again.log)" "0"
	grep -q 'already has the omp-termux PATH block' /tmp/vpty-again.log &&
		ok "pty again: says the block is already there" || no "pty again: silent about the existing block"
	chk "pty again: one block" "$(grep -c '# omp-termux: PATH' "$T/pty/.bashrc")" "1"

	pty "$T/pty" none /tmp/vpty-direct.log "bash $R/bin/omp-termux install"
	chk "direct install under a pty: exits 0" "$?" "0"
	chk "direct install under a pty: never asks" "$(grep -c 'Add to ' /tmp/vpty-direct.log)" "0"
else
	echo "  (skip: \`script\` not installed, every tty prompt path is untested)"
	skips=$((skips + 1))
fi

# A kept scope entry does not change what the device loads today, but it would shadow the CLI's pins on the
# next hand upgrade; the verb drops it even when it has nothing else to do.
mkdir -p "$T/.bun/install/global"
printf '{"dependencies":{"@oh-my-pi/pi-coding-agent":"%s","@oh-my-pi/pi-natives":"^%s"}}' "$V0" "$V2" >"$T/.bun/install/global/package.json"
: >"$LOG"
dev "file://$R19" install >/tmp/vkeep.log 2>&1; chk "kept entry: exits 0" "$?" "0"
grep -q 'nothing to do' /tmp/vkeep.log && ok "kept entry: still nothing to do" || { no "kept entry: no skip"; tail -3 /tmp/vkeep.log | sed 's|^|       |'; }
grep -q 'dropping the stale global entries: @oh-my-pi/pi-natives' /tmp/vkeep.log &&
	ok "kept entry: dropped anyway" || { no "kept entry: left in the manifest"; tail -3 /tmp/vkeep.log | sed 's|^|       |'; }
chk "kept entry: bun is asked to remove it" "$(grep -c 'remove -g @oh-my-pi/pi-natives' "$LOG")" "1"
rm -f "$T/.bun/install/global/package.json"
# Back to a cache-only device: the sections below model one whose omp bun never placed under the global tree.
rm -rf "$GLOBAL"

fake_curl "$FB/curl" "$V1" "$V1"   # this repository publishes $V1 now, which $R20 serves
: >"$LOG"; rm -f "$CACHE"
dev "file://$R20" install latest >/tmp/v3.log 2>&1; chk "install latest exit=0" "$?" "0"
grep -q "^omp-termux: omp $V1 ready ([0-9][0-9]* addon copies)$" /tmp/v3.log &&
	ok "install latest: reports the result on stdout" || { no "install latest: no result line"; tail -3 /tmp/v3.log | sed 's|^|       |'; }
chk "calls bun to upgrade" "$(grep -o "install -g @oh-my-pi/pi-coding-agent@$V1" "$LOG" | head -1)" "install -g @oh-my-pi/pi-coding-agent@$V1"
chk "addon in place in the new package" "$(ls "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V1@@@1/native" 2>/dev/null | tr '\n' ' ')" "pi_natives.android-arm64.node "
chk "hints bun's bin dir once it holds omp" "$(grep -c "PATH: $T/.bun/bin is not on your PATH" /tmp/v3.log)" "1"
chk "hints the tool's link dir too" "$(grep -c "PATH: $T/usr/bin is not on your PATH" /tmp/v3.log)" "1"

# Both directories on PATH: the reminder has nothing to say.
env -i HOME="$T" TMPDIR="$T/tmp" PREFIX="$T/usr" XDG_CONFIG_HOME="$T/.config" XDG_CACHE_HOME="$T/.cache" \
	TERMUX_VERSION=0.118 PATH="$T/.bun/bin:$T/usr/bin:$FB:/usr/bin:/bin" \
	OMP_TERMUX_RAW_BASE="file://$RAW" OMP_TERMUX_RELEASE_BASE="file://$R20" \
	"$TOOL" install >/tmp/vpath.log 2>&1
chk "both on PATH: no hint at all" "$(grep -c 'is not on your PATH' /tmp/vpath.log 2>/dev/null || true)" "0"
env -i HOME="$T" TMPDIR="$T/tmp" PREFIX="$T/usr" XDG_CONFIG_HOME="$T/.config" XDG_CACHE_HOME="$T/.cache" \
	TERMUX_VERSION=0.118 PATH="$T/.bun/bin:$T/usr/bin:$FB:/usr/bin:/bin" \
	OMP_TERMUX_RAW_BASE="file://$RAW" OMP_TERMUX_RELEASE_BASE="file://$R20" \
	"$TOOL" doctor >/tmp/vdoctor-ok.log 2>&1
chk "doctor: path ok when both are reachable" "$(grep -Ec '^path +ok$' /tmp/vdoctor-ok.log)" "1"

# Already at the published version: the release is never fetched, so nothing is downloaded.
: >"$LOG"; : >"$CURL_LOG"
dev "file:///tmp/vmissing" install latest >/tmp/v4.log 2>&1; chk "already up to date exits 0" "$?" "0"
grep -q 'nothing to do' /tmp/v4.log && ok "already up to date: says nothing to do" || no "already up to date: silent about nothing to do"
chk "already up to date: no download" "$(grep -c 'vmissing' "$CURL_LOG" 2>/dev/null || true)" "0"
chk "already up to date: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"

# An addon that is present but does not load must not reach the skip path: the release is fetched again.
: >"$LOG"; : >"$CURL_LOG"; : >"$T/bunfail"
dev "file://$R20" install latest >/tmp/vload.log 2>&1; loadrc=$?
rm -f "$T/bunfail"
chk "broken addon: the run fails on the load test" "$(nonzero "$loadrc")" "non0"
grep -q 'the installed addon does not load; reinstalling it' /tmp/vload.log &&
	ok "broken addon: says it is reinstalling" || { no "broken addon: silent about the reload"; tail -3 /tmp/vload.log | sed 's|^|       |'; }
grep -q "omp-termux: error: the addon at .* does not load" /tmp/vload.log &&
	ok "broken addon: the failure names the addon" || { no "broken addon: no addon error"; tail -3 /tmp/vload.log | sed 's|^|       |'; }
grep -q "  hint: run 'omp-termux verify' for the loader output" /tmp/vload.log &&
	ok "broken addon: the failure carries the verify hint" || no "broken addon: no hint line"
chk "broken addon: nothing to do is not printed" "$(grep -c 'nothing to do' /tmp/vload.log)" "0"
chk "broken addon: the release is fetched again" "$(grep -c 'pi_natives.android-arm64.node' "$CURL_LOG")" "1"
chk "broken addon: provisions the omp it needs" "$(grep -c 'install -g @oh-my-pi/pi-coding-agent@' "$LOG" 2>/dev/null || true)" "1"

# A device whose omp cannot start is not "current": the install must try the repair, and fail if it stays broken.
printf '#!/bin/sh\nexit 1\n' >"$T/.bun/bin/omp"
chmod +x "$T/.bun/bin/omp"
: >"$T/ompfail"; : >"$LOG"
dev "file://$R20" install >/tmp/vompfail.log 2>&1; omprc=$?
rm -f "$T/ompfail"
printf '#!/bin/sh\necho "omp $*"\n' >"$T/.bun/bin/omp"
chmod +x "$T/.bun/bin/omp"
chk "broken omp: the run fails" "$(nonzero "$omprc")" "non0"
grep -q 'nothing to do' /tmp/vompfail.log && no "broken omp: reported nothing to do" || ok "broken omp: does not report nothing to do"
grep -q 'omp does not start after the install' /tmp/vompfail.log &&
	ok "broken omp: says the install left it broken" || { no "broken omp: silent about the failure"; tail -3 /tmp/vompfail.log | sed 's|^|       |'; }


# Upstream is ahead of what this repository publishes: that is news, not a failure.
fake_curl "$FB/curl" "$V2" "$V1"   # upstream two ahead of what is published here
: >"$LOG"
dev "file://$R20" install latest >/tmp/vup.log 2>&1; chk "upstream ahead exits 0" "$?" "0"
grep -q "upstream $V2 is published but has no build here yet" /tmp/vup.log &&
	ok "upstream ahead: says the build is missing here" || no "upstream ahead: silent about the missing build"
fake_curl "$FB/curl" "$V1" "$V1"

# Behind and the release it needs is gone: a real failure, and nothing on the device changes — a kept scope
# entry included, which is only dropped on the paths that go on to act.
rm -rf "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V1@@@1"
rm -f "$T"/.bun/install/cache/@oh-my-pi/pi-natives@*/native/pi_natives.android-arm64.node "$T/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/pi_natives.android-arm64.node" 2>/dev/null || true
mkdir -p "$T/.bun/install/global"
printf '{"dependencies":{"@oh-my-pi/pi-coding-agent":"%s","@oh-my-pi/pi-natives":"^%s"}}' "$V0" "$V2" >"$T/.bun/install/global/package.json"
: >"$LOG"; dev "file:///tmp/vmissing" install latest >/tmp/v4.log 2>&1
chk "needed release missing exits !=0" "$(nonzero $?)" "non0"
chk "needed release missing: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"
chk "needed release missing: the kept entry is left alone" "$(grep -c 'remove -g' "$LOG" 2>/dev/null || true)" "0"
grep -q 'nothing was changed' /tmp/v4.log && ok "says nothing was changed" || no "silent about nothing was changed"
rm -f "$T/.bun/install/global/package.json"

# Each HTTP status class names what happened and changes nothing.
drop_all
: >"$LOG"; dev "https://example.invalid/missing" install latest >/tmp/v404.log 2>&1
chk "missing release (404): exits !=0" "$(nonzero $?)" "non0"
grep -q "no release for $V1 at https://example.invalid/missing/pi_natives.android-arm64.node; nothing was changed" /tmp/v404.log &&
	ok "404: names the version and the asset URL" || { no "404: wrong message"; tail -2 /tmp/v404.log | sed 's|^|       |'; }
chk "404: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"
: >"$LOG"; dev "https://example.invalid/denied" install latest >/tmp/v403.log 2>&1
chk "refused release (403): exits !=0" "$(nonzero $?)" "non0"
grep -q "the release server refused $V1 (HTTP 403); nothing was changed" /tmp/v403.log &&
	ok "403: reads as a refusal" || { no "403: wrong message"; tail -2 /tmp/v403.log | sed 's|^|       |'; }
: >"$LOG"; dev "https://example.invalid/r" install latest >/tmp/v5xx.log 2>&1
chk "failing server (504): exits !=0" "$(nonzero $?)" "non0"
grep -q "the release server failed (HTTP 504) for $V1; nothing was changed - run the install again" /tmp/v5xx.log &&
	ok "504: reads as a retry" || { no "504: wrong message"; tail -2 /tmp/v5xx.log | sed 's|^|       |'; }
chk "504: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"

# A release whose addon reports another version is a wrong or truncated download, not an install.
rm -f "$T"/.bun/install/cache/@oh-my-pi/pi-natives@*/native/pi_natives.android-arm64.node "$T/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/pi_natives.android-arm64.node" 2>/dev/null || true
: >"$LOG"; dev "file://$R19" install latest >/tmp/vwrong.log 2>&1
chk "wrong release exits !=0" "$(nonzero $?)" "non0"
grep -q "the downloaded addon is for $V0, not $V1" /tmp/vwrong.log && ok "names both versions" ||
	{ no "does not name both versions"; tail -2 /tmp/vwrong.log | sed 's|^|       |'; }
chk "wrong release: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"

# The device carries a version this repository never published (omp upgraded by hand): refuse, touch nothing.
# A hand-upgraded omp sits under bun's global tree; the cache keeps the copy bun resolved for it.
mkdir -p "$GLOBAL/pi-natives/native" "$GLOBAL/pi-coding-agent" "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native"
pkg_json "$V2" >"$GLOBAL/pi-natives/package.json"
pkg_json "$V2" >"$GLOBAL/pi-coding-agent/package.json"
pkg_json "$V2" >"$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/package.json"
cp "$R20/pi_natives.android-arm64.node" "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native/"
FA="$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native/pi_natives.android-arm64.node"
addon_before=$(sha256sum "$FA" | cut -d' ' -f1)
: >"$LOG"; dev "file://$R20" install latest >/tmp/vahead.log 2>&1
chk "device ahead exits !=0" "$(nonzero $?)" "non0"
grep -q "no build published here for the omp you run: $V2 (newest: omp-$V1)" /tmp/vahead.log &&
	ok "device ahead: names the versions" || { no "device ahead: does not name the versions"; tail -2 /tmp/vahead.log | sed 's|^|       |'; }
grep -q 'nothing was changed' /tmp/vahead.log && ok "device ahead: nothing was changed" || no "device ahead: silent about nothing changing"
chk "device ahead: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"
chk "device ahead: addon untouched" "$(sha256sum "$FA" | cut -d' ' -f1)" "$addon_before"

# the no-argument form hits the same guard, with the addon gone: a device whose owner upgraded omp by hand
rm -f "$FA"
rm -f "$T"/.bun/install/cache/@oh-my-pi/pi-natives@*/native/pi_natives.android-arm64.node "$T/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/pi_natives.android-arm64.node" 2>/dev/null || true

: >"$LOG"; dev "file://$R19" install >/tmp/vnoarg.log 2>&1
chk "no argument, device ahead exits !=0" "$(nonzero $?)" "non0"
grep -q "no build published here for the omp you run: $V2 (newest: omp-$V1)" /tmp/vnoarg.log &&
	ok "no argument, device ahead: names both versions" || { no "no argument, device ahead: does not name them"; tail -2 /tmp/vnoarg.log | sed 's|^|       |'; }
chk "no argument, device ahead: bun not called" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"

# The refusal covers the targets the tool picked; a version the caller names is theirs to step back to.
: >"$LOG"; dev "file://$R20" install "$V1" >/tmp/vstep.log 2>&1; chk "named version steps back" "$?" "0"
grep -q "no build published here" /tmp/vstep.log && no "named version: still refused" || ok "named version: not refused"
chk "named version: installs the version asked for" "$(grep -o "install -g @oh-my-pi/pi-coding-agent@$V1" "$LOG" | head -1)" "install -g @oh-my-pi/pi-coding-agent@$V1"
chk "named version: addon lands in that package" "$(ls "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V1@@@1/native" 2>/dev/null | tr '\n' ' ')" "pi_natives.android-arm64.node "
rm -rf "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1"   # later sections expect $V0/$V1 only

# A global pi-natives left over from an older install: bun keeps that manifest entry and hoists the newest
# version its range allows, so the tree resolves to a release this repository never built while the omp the
# device runs is the published one. The tool has to bring that tree back to the published version instead of
# reading it as a device ahead of us.
mkdir -p "$GLOBAL/pi-natives/native" "$GLOBAL/pi-coding-agent" "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native"
pkg_json "$V2" >"$GLOBAL/pi-natives/package.json"
pkg_json "$V0" >"$GLOBAL/pi-coding-agent/package.json"
pkg_json "$V2" >"$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/package.json"
{
	printf '{\n  "dependencies": {\n'
	printf '    "@oh-my-pi/pi-coding-agent": "%s",\n' "$V0"
	printf '    "@oh-my-pi/pi-natives": "^%s",\n' "$V2"
	printf '    "@oh-my-pi/pi-utils": "^%s"\n' "$V2"
	printf '  }\n}\n'
} >"$T/.bun/install/global/package.json"
fake_curl "$FB/curl" "$V1" "$V0"   # this repository's newest build is $V0, which $R19 serves
: >"$LOG"
dev "file://$R19" install latest >/tmp/vstale.log 2>&1
chk "stale tree: exits 0" "$?" "0"
grep -q 'no build published here' /tmp/vstale.log && no "stale tree: refused as a device ahead" ||
	ok "stale tree: not refused as a device ahead"
grep -q 'dropping the stale global entries: @oh-my-pi/pi-natives @oh-my-pi/pi-utils' /tmp/vstale.log &&
	ok "stale tree: names every entry it drops" || { no "stale tree: silent about the entries"; tail -3 /tmp/vstale.log | sed 's|^|       |'; }
grep -q 'remove -g @oh-my-pi/pi-natives' "$LOG" && ok "stale tree: the natives entry is dropped" ||
	no "stale tree: the natives entry stays"
grep -q 'remove -g @oh-my-pi/pi-utils' "$LOG" && ok "stale tree: the utils entry is dropped" ||
	no "stale tree: the utils entry stays"
chk "stale tree: the addon's package is named to force the tree" \
	"$(grep -o "install -g @oh-my-pi/pi-coding-agent@$V0 @oh-my-pi/pi-natives@$V0" "$LOG" | head -1)" \
	"install -g @oh-my-pi/pi-coding-agent@$V0 @oh-my-pi/pi-natives@$V0"
[ "$(grep -c 'remove -g @oh-my-pi/pi-natives' "$LOG")" -ge 2 ] &&
	ok "stale tree: the pin it wrote is taken back out" || no "stale tree: the pin stays in the manifest"
chk "stale tree: the tree omp loads becomes $V0" \
	"$(python3 -c "import json;print(json.load(open('$GLOBAL/pi-natives/package.json'))['version'])")" "$V0"
chk "stale tree: the addon lands in the tree omp loads" "$(ls "$GLOBAL/pi-natives/native" | tr '\n' ' ')" "pi_natives.android-arm64.node "
chk "stale tree: the result counts the leftover copies" \
	"$(grep -c "^omp-termux: omp $V0 ready ([0-9][0-9]* addon copies, [0-9][0-9]* leftover)\$" /tmp/vstale.log)" "1"
: >"$LOG"
dev "file://$R19" install >/tmp/vstale2.log 2>&1
chk "stale tree: the second run exits 0" "$?" "0"
grep -q 'nothing to do' /tmp/vstale2.log && ok "stale tree: the second run is settled" ||
	{ no "stale tree: the second run still finds work"; tail -3 /tmp/vstale2.log | sed 's|^|       |'; }
chk "stale tree: the second run leaves bun alone" "$(grep -c 'install -g' "$LOG" 2>/dev/null || true)" "0"
rm -rf "$GLOBAL" "$T/.bun/install/global/package.json" "$T/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1" "$T/.bun/install/cache/node_modules"
fake_curl "$FB/curl" "$V1" "$V1"   # back to the sections below, which model a cache-only device

# The tree can be off target for a reason the manifest does not show (bun's own resolution, a copy it kept):
# naming the addon's package forces it, so the device still ends at the published version.
mkdir -p "$GLOBAL/pi-natives/native" "$GLOBAL/pi-coding-agent"
pkg_json "$V1" >"$GLOBAL/pi-natives/package.json"
pkg_json "$V0" >"$GLOBAL/pi-coding-agent/package.json"
rm -f "$T/.bun/install/global/package.json"
fake_curl "$FB/curl" "$V1" "$V0"
: >"$LOG"
dev "file://$R19" install latest >/tmp/vforce.log 2>&1
chk "forced tree: exits 0" "$?" "0"
grep -q 'dropping the stale global entries' /tmp/vforce.log && no "forced tree: dropped entries that were never listed" ||
	ok "forced tree: nothing to drop"
grep -q "install -g @oh-my-pi/pi-coding-agent@$V0 @oh-my-pi/pi-natives@$V0" "$LOG" &&
	ok "forced tree: the addon's package is named" || { no "forced tree: only the CLI was named"; tail -3 /tmp/vforce.log | sed 's|^|       |'; }
grep -q 'remove -g @oh-my-pi/pi-natives' "$LOG" && ok "forced tree: the pin is taken back out" ||
	no "forced tree: the pin stays in the manifest"
chk "forced tree: the tree omp loads becomes $V0" \
	"$(python3 -c "import json;print(json.load(open('$GLOBAL/pi-natives/package.json'))['version'])")" "$V0"
chk "forced tree: the addon lands in the tree omp loads" "$(ls "$GLOBAL/pi-natives/native" | tr '\n' ' ')" "pi_natives.android-arm64.node "
rm -rf "$GLOBAL" "$T/.bun/install/cache/node_modules"
fake_curl "$FB/curl" "$V1" "$V1"

chk "update-self on identical content: already up to date" "$(dev "file://$R19" update-self 2>&1 | grep -c 'already up to date')" "1"
printf '\n# moved on\n' >>"$RAW/bin/omp-termux"
rm -f "$CACHE"
dev "file://$R19" status >/tmp/vcache.log 2>&1   # populates the cached view of the world
chk "status reports the published build" "$(grep -Ec "^newest +omp-$V1$" /tmp/vcache.log)" "1"
chk "status reports the tool version" "$(grep -Ec '^tool +omp-termux v[0-9.]+ \([0-9a-f]{12}\)$' /tmp/vcache.log)" "1"
chk "hint: one line when main differs" "$(dev "file://$R19" status 2>&1 >/dev/null | grep -c 'omp-termux update available:')" "1"
chk "hint: names both versions and hashes" \
	"$(dev "file://$R19" status 2>&1 >/dev/null | grep -c 'update available: v[0-9.]* ([0-9a-f]\{12\}) -> v[0-9.]* ([0-9a-f]\{12\}); run')" "1"
dev "file://$R19" update-self >/tmp/v5.log 2>&1; chk "update-self on changed content exits 0" "$?" "0"
grep -q 'updated [0-9a-f]\{12\} -> [0-9a-f]\{12\}' /tmp/v5.log && ok "prints both hashes" || no "does not print both hashes"
chk "update-self drops the cached view" "$([ -f "$CACHE" ] && echo present || echo gone)" "gone"
chk "hint: silent when main matches" "$(dev "file://$R19" status 2>&1 >/dev/null | grep -c 'update available')" "0"

: >"$CURL_LOG"
dev "file://$R19" status >/tmp/vttl.log 2>&1
chk "ttl: no request while the cache is fresh" "$(grep -c 'bin/omp-termux\|releases/latest' "$CURL_LOG" 2>/dev/null || true)" "0"
# A cache another copy wrote (the bootstrap, a manual copy, an older version of this test) describes a file
# that is not this one: trusting its remote hash would report an update that does not exist.
sed -i 's/^hash=.*/hash=0/; s/^self=.*/self=0/' "$CACHE"
: >"$CURL_LOG"
chk "cache from another copy: no invented hint" "$(dev "file://$R19" status 2>&1 >/dev/null | grep -c 'update available')" "0"
chk "cache from another copy: re-checks" "$(grep -c 'bin/omp-termux' "$CURL_LOG" 2>/dev/null || true)" "1"
chk "cache from another copy: records this copy" "$(grep -c "^self=$(sha256sum "$T/.local/opt/omp-termux/bin/omp-termux" | cut -d' ' -f1)$" "$CACHE")" "1"
rm -f "$CACHE"; : >"$CURL_LOG"
chk "opt-out: no hint" "$(dev "file://$R19" status "" 1 2>&1 >/dev/null | grep -c 'update available')" "0"
chk "opt-out: no request" "$(grep -c 'omp-termux' "$CURL_LOG" 2>/dev/null || true)" "0"
cp "$R/bin/omp-termux" "$RAW/bin/omp-termux"   # restore: later sections fetch the tool from here
printf 'if then fi((\n' >"$RAW/bin/omp-termux"
keep=$(sha256sum "$T/.local/opt/omp-termux/bin/omp-termux" | cut -c1-12)
dev "file://$R19" update-self >/tmp/v6.log 2>&1; chk "broken script exits !=0" "$(nonzero $?)" "non0"
cp "$R/bin/omp-termux" "$RAW/bin/omp-termux"
chk "broken script leaves the old copy intact" "$(sha256sum "$T/.local/opt/omp-termux/bin/omp-termux" | cut -c1-12)" "$keep"
chk "update-self leaves no .new behind" "$(ls "$T/.local/opt/omp-termux/bin" | tr '\n' ' ')" "omp-termux "

echo
echo "== two bun roots: install into the one carrying omp (the tool's shell has neither XDG nor bun's bin)"
# The legacy root carries a newer addon but no omp: picking by rule order upgrades the root nobody runs.
mkdir -p "$T/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-coding-agent" \
	"$T/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native"
pkg_json "$V0" >"$T/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-coding-agent/package.json"
pkg_json "$V0" >"$T/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-natives/package.json"
cp "$R/out/pi_natives.android-arm64.node" "$T/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/"
: >"$LOG"
dev "file://$R20" install latest >/tmp/vroots.log 2>&1
chk "two roots: upgrade exits 0" "$?" "0"
grep -q "installing omp $V1 (currently " /tmp/vroots.log && ok "two roots: picked the root carrying omp" || no "two roots: picked the wrong root"
chk "two roots: root pinned (BUN_INSTALL)" "$(grep -o "BUN_INSTALL=$T/.cache/.bun\$" "$LOG" | head -1)" "BUN_INSTALL=$T/.cache/.bun"
chk "two roots: new package lands in that root" "$(ls "$T/.cache/.bun/install/cache/@oh-my-pi/pi-natives@$V1@@@1/native" 2>/dev/null | tr '\n' ' ')" "pi_natives.android-arm64.node "

echo
echo "== a tree with the CLI package but no bin/omp is repaired"
rm -f "$T/.cache/.bun/bin/omp" "$T/.bun/bin/omp"
: >"$LOG"
dev "file://$R20" install latest >/tmp/vnobin.log 2>&1
chk "missing bin/omp: exits 0" "$?" "0"
grep -q "installing omp $V1 (currently $V1)" /tmp/vnobin.log &&
	ok "missing bin/omp: reinstalls the same version to restore the bin" ||
	{ no "missing bin/omp: no reinstall for the missing bin"; tail -3 /tmp/vnobin.log | sed 's|^|       |'; }
chk "missing bin/omp: bun is asked to reinstall" "$(grep -c "install -g @oh-my-pi/pi-coding-agent@$V1" "$LOG")" "1"
[ -x "$T/.cache/.bun/bin/omp" ] && ok "missing bin/omp: recreated" || no "missing bin/omp: not recreated"

echo
echo "== omp declares a newer bun than the device runs: install upgrades bun"
CLI="$T/.cache/.bun/install/cache/@oh-my-pi/pi-coding-agent@$V1@@@1"
mkdir -p "$CLI/dist" "$T/.cache/.bun/bin"
printf '#!/bin/sh\necho "omp $*"\n' >"$CLI/dist/cli.js"
chmod +x "$CLI/dist/cli.js"
printf '{"name":"@oh-my-pi/pi-coding-agent","version":"%s","engines":{"bun":">=1.4.4"}}' "$V1" >"$CLI/package.json"
ln -sfn "$CLI/dist/cli.js" "$T/.cache/.bun/bin/omp"
printf '1.4.2\n' >"$T/bun-version"
: >"$LOG"
dev "file://$R20" install "$R20/pi_natives.android-arm64.node" >/tmp/vbunfloor.log 2>&1
chk "bun floor: install exits 0" "$?" "0"
grep -q 'omp requires bun >= 1.4.4 (found 1.4.2)' /tmp/vbunfloor.log &&
	ok "bun floor: says why it upgrades" ||
	{ no "bun floor: silent about the upgrade"; tail -3 /tmp/vbunfloor.log | sed 's|^|       |'; }
chk "bun floor: bun version upgraded" "$(cat "$T/bun-version")" "1.4.4"
: >"$LOG"
dev "file://$R20" install "$R20/pi_natives.android-arm64.node" >/tmp/vbunfloor2.log 2>&1
chk "bun floor: a second install exits 0" "$?" "0"
chk "bun floor: no second upgrade" "$(grep -c 'upgrading bun' /tmp/vbunfloor2.log)" "0"

echo
echo "== install refreshes the newest-release fact status reads"
fake_curl "$FB/curl" "$V1" "$V1"   # the live lookup answers $V1, which the tree already runs
mkdir -p "$(dirname "$CACHE")"
printf 'release=0.0.1\nrelease_checked_at=%s\n' "$(date +%s)" >"$CACHE"
: >"$LOG"
dev "file://$R20" install latest >/tmp/vreleasecache.log 2>&1
chk "release cache: install exits 0" "$?" "0"
chk "release cache: newest here refreshed" \
	"$(sed -n 's/^release=//p' "$CACHE")" "$V1"

echo
echo "== a local artifact provisions the omp it belongs to"
TM=/tmp/vmismatch
case "$TM" in /tmp/*) ;; *) echo "verify: refusing to touch $TM" >&2; exit 1 ;; esac
rm -rf "$TM"; mkdir -p "$TM/usr/bin" "$TM/tmp" "$TM/.config"
: >"$LOG"
env -i HOME="$TM" TMPDIR="$TM/tmp" PREFIX="$TM/usr" XDG_CONFIG_HOME="$TM/.config" XDG_CACHE_HOME="$TM/.cache" \
	TERMUX_VERSION=0.118 PATH="$FB/tools:$FB" \
	bash "$R/bin/omp-termux" install "$R/out/pi_natives.android-arm64.node" >/tmp/vmismatch.log 2>&1
chk "a local artifact: exits 0" "$?" "0"
grep -q "install -g @oh-my-pi/pi-coding-agent@$V0" "$LOG" && ok "a local artifact: provisions the matching omp" ||
	{ no "a local artifact: the omp was not provisioned"; tail -3 /tmp/vmismatch.log | sed 's|^|       |'; }
chk "a local artifact: the addon lands beside that omp" \
	"$(ls "$TM/.cache/.bun/install/cache/@oh-my-pi/pi-natives@$V0@@@1/native" 2>/dev/null | tr '\n' ' ')" "pi_natives.android-arm64.node "
chk "no stray files on the device" \
	"$(find "$TM" -type f -not -path '*/.config/*' -not -path '*/.bun/*' -not -path '*/.cache/*' -not -path '*/.local/*' 2>/dev/null | tr '\n' ' ')" ""
chk "the self-update check leaves no scratch behind" "$(ls -A "$T/tmp" | wc -l)" "0"

echo "== a failed install: the scratch root does not survive it"
TF2=/tmp/vfailscratch
case "$TF2" in /tmp/*) ;; *) echo "verify: refusing to touch $TF2" >&2; exit 1 ;; esac
rm -rf "$TF2"; mkdir -p "$TF2/.config" "$TF2/tmp"
env -i HOME="$TF2" TMPDIR="$TF2/tmp" PREFIX="$TF2/usr" XDG_CONFIG_HOME="$TF2/.config" XDG_CACHE_HOME="$TF2/.cache" \
	TERMUX_VERSION=0.118 PATH="$FB/tools:$FB" OMP_TERMUX_RELEASE_BASE="file:///tmp/vmissing" \
	bash "$R/bin/omp-termux" install latest >/tmp/vfailscratch.log 2>&1
chk "failed install: exits !=0" "$(nonzero $?)" "non0"
grep -q 'nothing was changed' /tmp/vfailscratch.log && ok "failed install: says nothing was changed" ||
	{ no "failed install: silent about the state"; tail -2 /tmp/vfailscratch.log | sed 's|^|       |'; }
chk "failed install: removes the scratch root" \
	"$([ -e "$TF2/.cache/omp-termux" ] && echo present || echo gone)" "gone"
chk "failed install: leaves no run.<pid> anywhere" \
	"$(find "$TF2" -name 'run.[0-9]*' 2>/dev/null | wc -l)" "0"

echo "== workstation → device: the build half drives the target over ssh (stubbed ssh/scp, fake device)"
TS=/tmp/vssh; FS=/tmp/vsshbin
case "$TS$FS" in /tmp/*) ;; *) echo "verify: refusing to touch $TS$FS" >&2; exit 1 ;; esac
rm -rf "$TS" "$FS"
mkdir -p "$TS/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native" "$TS/usr/bin" "$TS/tmp" "$TS/.config" "$FS"
pkg_json "$V0" >"$TS/.bun/install/global/node_modules/@oh-my-pi/pi-natives/package.json"
# The fake device resolves its tools here, so the host's /usr/bin/omp (if any) cannot leak into it.
fake_tools "$FS/tools"
# ssh runs the command line it is handed against the fake device's HOME; scp copies into it. Both log.
cat >"$FS/ssh" <<'STUB'
#!/bin/sh
printf 'ssh %s\n' "$*" >>/tmp/vssh.log
while [ $# -gt 0 ]; do case "$1" in -p) shift 2 ;; -o) shift 2 ;; *) break ;; esac; done
shift                                       # the host
exec env HOME=/tmp/vssh TMPDIR=/tmp/vssh/tmp PREFIX=/tmp/vssh/usr XDG_CONFIG_HOME=/tmp/vssh/.config \
	XDG_CACHE_HOME=/tmp/vssh/.cache TERMUX_VERSION=0.118 PATH="/tmp/vsshbin/tools:/tmp/vsshbin" sh -c "$*"
STUB
cat >"$FS/scp" <<'STUB'
#!/bin/sh
printf 'scp %s\n' "$*" >>/tmp/vssh.log
src=""; dst=""
while [ $# -gt 0 ]; do
	case "$1" in
		-P) shift 2 ;;
		-*) shift ;;
		*:*) dst="$1"; shift ;;
		*) [ -z "$src" ] && src="$1"; shift ;;
	esac
done
rel="$(printf '%s' "$dst" | sed 's/^[^:]*://; s|^~/*||')"
case "$rel" in /*) dir="$rel" ;; *) dir="/tmp/vssh/$rel" ;; esac
mkdir -p "$dir"
exec cp -f "$src" "$dir/"
STUB
# A bun that behaves like the real one for both the addon load probe and a global install.
cat >"$FS/bun" <<'STUB'
#!/bin/sh
case "$1" in
	--version) echo 1.4.4; exit 0 ;;
esac
case "${2:-}" in
	*/native/index.js)
		d="${2%/native/index.js}"
		if [ -f "$d/native/pi_natives.android-arm64.node" ]; then
			echo "android-arm64|17|ok|"; exit 0
		fi
		echo "cannot load the addon" >&2; exit 1
		;;
esac
if [ "$1" = install ] && [ "$2" = -g ]; then
	v="${3#@oh-my-pi/pi-coding-agent@}"
	root="${BUN_INSTALL:-$HOME/.bun}"
	p="$root/install/cache/@oh-my-pi/pi-natives@$v@@@1"
	mkdir -p "$p/native"
	echo "{\"name\":\"@oh-my-pi/pi-natives\",\"version\":\"$v\"}" >"$p/package.json"
	g="$root/install/global/node_modules/@oh-my-pi"
	mkdir -p "$g/pi-coding-agent" "$root/bin"
	echo "{\"name\":\"@oh-my-pi/pi-coding-agent\",\"version\":\"$v\"}" >"$g/pi-coding-agent/package.json"
	printf '#!/bin/sh\necho "omp $*"\n' >"$root/bin/omp"
	chmod +x "$root/bin/omp"
fi
exit 0
STUB
chmod +x "$FS"/*
: >/tmp/vssh.log
env -i HOME="$TW" TMPDIR="$TW/tmp" XDG_CONFIG_HOME="$TW/.config" OMP_TERMUX_HOST=user@device OMP_TERMUX_PORT=8022 \
	PATH="$FS:/usr/bin:/bin" bash "$R/dev/omp-termux-dev" install "$R/out/pi_natives.android-arm64.node" >/tmp/vssh-install.log 2>&1
chk "device install exits 0" "$?" "0"
chk "device install: no rebuild for a local artifact" "$(grep -c 'cross-compiling' /tmp/vssh-install.log)" "0"
chk "device install: uploads the tool and the artifact" \
	"$([ "$(grep -c '^scp -P 8022' /tmp/vssh.log)" -ge 2 ] && echo yes)" "yes"
grep -q "^scp .*out/pi_natives\.android-arm64\.node user@device:~/.cache/omp-termux/build/$" /tmp/vssh.log &&
	ok "device install: the artifact goes to ~/.cache/omp-termux/build" || no "device install: artifact not uploaded to the build scratch"
grep -q "^scp .*/bin/omp-termux user@device:~/.cache/omp-termux/build/$" /tmp/vssh.log &&
	ok "device install: the tool goes to the same scratch" || no "device install: tool not uploaded there"
chk "device install: the device ends up with the addon" \
	"$(ls "$TS/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native" | tr '\n' ' ')" "pi_natives.android-arm64.node "
chk "device install: the device keeps the tool" "$([ -f "$TS/.local/opt/omp-termux/bin/omp-termux" ] && echo yes)" "yes"
chk "device install: leaves no scratch behind" "$([ -d "$TS/.cache/omp-termux" ] && echo present || echo gone)" "gone"
chk "device install: verifies on the device" "$(grep -c '^omp-termux: verify ok$' /tmp/vssh-install.log)" "1"
env -i HOME="$TW" TMPDIR="$TW/tmp" XDG_CONFIG_HOME="$TW/.config" OMP_TERMUX_HOST=user@device OMP_TERMUX_PORT=8022 \
	PATH="$FS:/usr/bin:/bin" bash "$R/dev/omp-termux-dev" status >/tmp/vssh-status.log 2>&1
chk "device status exits 0" "$?" "0"
grep -Eq '^ +tool +~/\.cache/omp-termux/build/omp-termux$' /tmp/vssh-status.log &&
	ok "device status: ran the uploaded copy on the device" || no "device status: did not reach the device"

echo "== the build half's upload scratch: OMP_TERMUX_CACHE_HOME moves it"
: >/tmp/vssh.log
rm -rf "$TS/.cache/omp-termux"
env -i HOME="$TW" TMPDIR="$TW/tmp" XDG_CONFIG_HOME="$TW/.config" OMP_TERMUX_HOST=user@device OMP_TERMUX_PORT=8022 \
	OMP_TERMUX_CACHE_HOME="$TS/scratch-abs" PATH="$FS:/usr/bin:/bin" \
	bash "$R/dev/omp-termux-dev" status >/tmp/vssh-status2.log 2>&1
chk "scratch override: exits 0" "$?" "0"
grep -q "d=$TS/scratch-abs/build" /tmp/vssh.log && ok "scratch override: the absolute value is used as it stands" ||
	no "scratch override: did not ask for that directory"
grep -q "^scp .*user@device:$TS/scratch-abs/build/$" /tmp/vssh.log && ok "scratch override: the tool is uploaded there" ||
	no "scratch override: uploaded to the wrong directory"
chk "scratch override: the default scratch stays untouched" "$([ -d "$TS/.cache/omp-termux" ] && echo present || echo gone)" "gone"
chk "scratch override: removed afterwards" "$([ -d "$TS/scratch-abs" ] && echo present || echo gone)" "gone"

echo "== XDG roots (BUN_INSTALL / XDG_CACHE_HOME / ~/.bun)"
TX=/tmp/verify-xdg; FX=/tmp/verify-xbin; RX=/tmp/verify-xrel
case "$TX$FX$RX" in /tmp/*) ;; *) echo "verify: refusing to touch $TX" >&2; exit 1 ;; esac
rm -rf "$TX" "$FX" "$RX"
mkdir -p "$TX" "$FX" "$RX"
XDGR="$TX/.cache/.bun"; LEGR="$TX/.bun"
XPKG="$XDGR/install/cache/@oh-my-pi/pi-natives@$V2@@@1"
mkdir -p "$XPKG/native" "$XDGR/install/global/node_modules/@oh-my-pi/pi-natives/native" \
	"$LEGR/install/cache/@oh-my-pi/pi-natives@$V0@@@1/native" "$XDGR/bin" "$TX/usr/bin" "$TX/tmp" "$TX/.config"
pkg_json "$V2" >"$XPKG/package.json"
pkg_json "$V2" >"$XDGR/install/global/node_modules/@oh-my-pi/pi-natives/package.json"
pkg_json "$V0" >"$LEGR/install/cache/@oh-my-pi/pi-natives@$V0@@@1/package.json"
cp "$R/out/pi_natives.android-arm64.node" "$LEGR/install/cache/@oh-my-pi/pi-natives@$V0@@@1/native/"
python3 -c "
import pathlib
b = pathlib.Path('$R/out/pi_natives.android-arm64.node').read_bytes()
pathlib.Path('$RX/pi_natives.android-arm64.node').write_bytes(b.replace(b'$S0', b'$S2'))"
fake_curl "$FX/curl" "$V1" "$V2"   # this repository publishes the $V2 the fixture carries
printf '#!/bin/sh\ncase "$2" in */native/index.js) echo "android-arm64|17|ok|" ;; esac\nexit 0\n' >"$FX/bun"
printf '#!/bin/sh\nexit 0\n' >"$XDGR/bin/omp"   # something to run in the root in use, so its bin dir is named
chmod +x "$FX/curl" "$FX/bun" "$XDGR/bin/omp"
env -i HOME="$TX" XDG_CACHE_HOME="$TX/.cache" TMPDIR="$TX/tmp" PREFIX="$TX/usr" XDG_CONFIG_HOME="$TX/.config" \
	TERMUX_VERSION=0.118 PATH="$FX:/usr/bin:/bin" OMP_TERMUX_RELEASE_BASE="file://$RX" \
	bash "$R/bin/omp-termux" install >/tmp/verify-xdg.log 2>&1
chk "XDG root: install uses the version it should" "$(grep -c "fetching pi-natives $V2" /tmp/verify-xdg.log)" "1"
[ -f "$XPKG/native/pi_natives.android-arm64.node" ] && ok "XDG root: addon lands in the package in use" || no "XDG root: addon missing from the package in use"
[ -d "$LEGR/install/cache/@oh-my-pi/pi-natives@$V0@@@1" ] && no "XDG root: old-root copy not reclaimed" || ok "XDG root: old-root copy reclaimed by the rules"
chk "XDG root: the PATH hint names the root in use" "$(grep -c "PATH: $XDGR/bin is not on your PATH" /tmp/verify-xdg.log)" "1"
chk "XDG root: and not the other root's bin" "$(grep -c "PATH: $LEGR/bin is not on your PATH" /tmp/verify-xdg.log)" "0"

echo "== the resolved environment: XDG and BUN_INSTALL decide the root and the scratch"
# The dev half no longer probes the root rule over ssh; only the tool's own rule
# is checked here. A relative XDG value (which bun refuses outright) must fall through to an absolute path
# instead of becoming one, and the tool's scratch must follow the XDG cache directory.
XR=/tmp/verify-roots
case "$XR" in /tmp/*) ;; *) echo "verify: refusing to touch $XR" >&2; exit 1 ;; esac
rm -rf "$XR"
mkdir -p "$XR/usr/bin" "$XR/tmp" "$XR/.config"
for r in "$XR/.bun" "$XR/.cache/.bun" "$XR/bi" "$XR/elsewhere/.cache/.bun"; do
	mkdir -p "$r/install/global/node_modules/@oh-my-pi/pi-coding-agent" "$r/install/global/node_modules/@oh-my-pi/pi-natives/native"
	printf '{"name":"@oh-my-pi/pi-coding-agent","version":"9.9.9"}' >"$r/install/global/node_modules/@oh-my-pi/pi-coding-agent/package.json"
	pkg_json "$V0" >"$r/install/global/node_modules/@oh-my-pi/pi-natives/package.json"
done
printf '%s' "$S0" >"$XR/adon.node"
tool_root() { # $1 = home, rest = env assignments
	local home="$1"
	shift
	env -i HOME="$home" "$@" PATH="$PATH" bash -c "source '$R/bin/omp-termux'; resolve_env; printf '%s\n' \"\$BUN_HOME\""
}
tool_cache() { # $1 = home, rest = env assignments; the tool's own scratch answer
	local home="$1"
	shift
	env -i HOME="$home" "$@" PATH="$PATH" bash -c "source '$R/bin/omp-termux'; resolve_env; printf '%s\n' \"\$CACHE_HOME\""
}
tool_version() { # $1 = home, rest = env assignments; the pi-natives the root in use carries
	local home="$1"
	shift
	env -i HOME="$home" "$@" PATH="$PATH" bash -c "source '$R/bin/omp-termux'; resolve_env; installed_state" |
		cut -d'|' -f1
}
roots_case() { # $1 = home, $2 = label, $3 = the root expected there; rest = env assignments
	local home="$1" label="$2" want="$3" t
	shift 3
	t="$(tool_root "$home" "$@")"
	chk "$label" "$t" "$want"
	case "$t" in /*) ;; *) no "$label: the root in use is not absolute ($t)" ;; esac
}
roots_case "$XR" "no XDG at all: bun's own root wins" "$XR/.bun"
mkdir -p "$XR/home2/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-coding-agent"
printf '{"name":"@oh-my-pi/pi-coding-agent","version":"9.9.9"}' >"$XR/home2/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-coding-agent/package.json"
roots_case "$XR/home2" "only the XDG-era root exists: it is the root in use" "$XR/home2/.cache/.bun"
roots_case "$XR" "XDG_CACHE_HOME set: its root is the root in use" "$XR/.cache/.bun" XDG_CACHE_HOME="$XR/.cache"
roots_case "$XR" "XDG_CACHE_HOME exported empty: bun's own root wins" "$XR/.bun" XDG_CACHE_HOME=
roots_case "$XR" "BUN_INSTALL set: the root in use is that root" "$XR/bi" BUN_INSTALL="$XR/bi"
ln -sfn "$XR/bi" "$XR/bi-link"
chk "symlinked BUN_INSTALL: the root is the link" "$(tool_root "$XR" BUN_INSTALL="$XR/bi-link")" "$XR/bi-link"
chk "symlinked BUN_INSTALL: the package is still visible" "$(tool_version "$XR" BUN_INSTALL="$XR/bi-link")" "$V0"
chk "XDG_CACHE_HOME: the scratch follows it" "$(tool_cache "$XR" XDG_CACHE_HOME="$XR/cache2")" "$XR/cache2/omp-termux"
chk "OMP_TERMUX_CACHE_HOME wins over XDG" "$(tool_cache "$XR" OMP_TERMUX_CACHE_HOME="$XR/mine" XDG_CACHE_HOME="$XR/cache2")" "$XR/mine"
chk "relative XDG_CACHE_HOME: falls through to bun's own root" "$( cd "$XR/elsewhere" && tool_root "$XR" XDG_CACHE_HOME=.cache )" "$XR/.bun"
chk "relative XDG_CACHE_HOME: the scratch is absolute too" \
	"$( cd "$XR/elsewhere" && tool_cache "$XR" XDG_CACHE_HOME=.cache )" "$XR/.cache/omp-termux"
chk "relative OMP_TERMUX_CACHE_HOME: ignored" "$(tool_cache "$XR" OMP_TERMUX_CACHE_HOME=mine)" "$XR/.cache/omp-termux"
chk "OMP_TERMUX_CACHE_HOME = HOME is ignored" "$(tool_cache "$XR" OMP_TERMUX_CACHE_HOME="$XR" 2>/dev/null)" "$XR/.cache/omp-termux"
chk "OMP_TERMUX_CACHE_HOME = / is ignored" "$(tool_cache "$XR" OMP_TERMUX_CACHE_HOME=/ 2>/dev/null)" "$XR/.cache/omp-termux"
( cd "$XR/elsewhere" && env -i HOME="$XR" XDG_CACHE_HOME=.cache TMPDIR="$XR/tmp" PREFIX="$XR/usr" XDG_CONFIG_HOME="$XR/.config" \
	TERMUX_VERSION=0.118 OMP_TERMUX_NO_UPDATE_CHECK=1 PATH="$FX:/usr/bin:/bin" bash "$R/bin/omp-termux" install "$XR/adon.node" ) >/tmp/verify-relroot.log 2>&1
chk "relative XDG_CACHE_HOME: install exits 0" "$?" "0"
[ -f "$XR/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/pi_natives.android-arm64.node" ] &&
	[ -f "$XR/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/pi_natives.android-arm64.node" ] &&
	ok "relative XDG_CACHE_HOME: the addon lands in every root that exists" || no "relative XDG_CACHE_HOME: addon missing from a root"
[ -f "$XR/elsewhere/.cache/.bun/install/global/node_modules/@oh-my-pi/pi-natives/native/pi_natives.android-arm64.node" ] &&
	no "relative XDG_CACHE_HOME: the decoy under the current directory took the addon" ||
	ok "relative XDG_CACHE_HOME: the decoy under the current directory was left alone"

echo "== BUN_INSTALL wins over both default roots"
BI="$TX/bi"
mkdir -p "$BI/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native" "$TX/usr/bin"
pkg_json "$V2" >"$BI/install/cache/@oh-my-pi/pi-natives@$V2@@@1/package.json"
env -i HOME="$TX" BUN_INSTALL="$BI" XDG_CACHE_HOME="$TX/.cache" TMPDIR="$TX/tmp" PREFIX="$TX/usr" \
	XDG_CONFIG_HOME="$TX/.config" TERMUX_VERSION=0.118 PATH="$FX:/usr/bin:/bin" \
	OMP_TERMUX_RELEASE_BASE="file://$RX" bash "$R/bin/omp-termux" install >/tmp/verify-bi.log 2>&1
[ -f "$BI/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native/pi_natives.android-arm64.node" ] &&
	ok "BUN_INSTALL root got the addon" || no "BUN_INSTALL root got no addon"

echo "== fresh device: curl bootstrap (no bun, no omp)"
TF=/tmp/verify-fresh; FF=/tmp/verify-fbin; RF=/tmp/verify-frel; FW=/tmp/verify-fraw
case "$TF$FF$RF$FW" in /tmp/*) ;; *) echo "verify: refusing to touch $TF" >&2; exit 1 ;; esac
rm -rf "$TF" "$FF" "$RF" "$FW"
mkdir -p "$TF" "$FF" "$RF" "$FW/bin" "$TF/usr/bin" "$TF/tmp" "$TF/.config"
fake_tools "$FF/tools"
cp "$R/bin/omp-termux" "$FW/bin/omp-termux"
python3 -c "
import pathlib
b = pathlib.Path('$R/out/pi_natives.android-arm64.node').read_bytes()
pathlib.Path('$RF/pi_natives.android-arm64.node').write_bytes(b.replace(b'$S0', b'$S2'))"
fake_curl "$FF/curl" "$V2" "$V2"
cat >"$FF/pkg" <<'PEOF'
#!/bin/sh
# stand-in for Termux' pkg: drops a fake bun where bun would live
printf '%s\n' "pkg $* PKGROOT=${PKGROOT:-UNSET}" >>"$PKGLOG"
case "$1" in
install)
	mkdir -p "$PKGROOT/bin"
	cat >"$PKGROOT/bin/bun" <<'BUNF'
#!/bin/sh
echo "bun $*" >>"$BUNLOG"
case "${2:-}" in
*/native/index.js)
	d="${2%/native/index.js}"
	if [ -f "$d/native/pi_natives.android-arm64.node" ]; then
		echo "android-arm64|17|ok|"; exit 0
	fi
	echo "cannot load the addon" >&2; exit 1
	;;
esac
if [ "$1" = install ] && [ "$2" = -g ]; then
	v="${3#@oh-my-pi/pi-coding-agent@}"
	p="$PKGROOT/install/cache/@oh-my-pi/pi-natives@$v@@@1"
	mkdir -p "$p/native"
	echo "{\"name\":\"@oh-my-pi/pi-natives\",\"version\":\"$v\"}" >"$p/package.json"
	mkdir -p "$PKGROOT/bin"
	printf '#!/bin/sh\necho "omp $*"\n' >"$PKGROOT/bin/omp"
	chmod +x "$PKGROOT/bin/omp"
fi
exit 0
BUNF
	chmod +x "$PKGROOT/bin/bun"
	exit 0 ;;
esac
exit 0
PEOF
chmod +x "$FF/curl" "$FF/pkg"
: >"$TF/bun.log"; : >"$TF/pkg.log"
# A system-wide bun would make the tool think bun is already there, so hide it behind a bind mount of /dev/null
# inside a private mount namespace. Without that privilege the case is skipped.
skipped=0
if unshare -rm true 2>/dev/null; then
	env -i HOME="$TF" XDG_CACHE_HOME= TMPDIR="$TF/tmp" PREFIX="$TF/usr" XDG_CONFIG_HOME="$TF/.config" \
		TERMUX_VERSION=0.118 PATH="$FF/tools:$FF" PKGROOT="$TF/.bun" BUNLOG="$TF/bun.log" \
		PKGLOG="$TF/pkg.log" OMP_TERMUX_RAW_BASE="file://$FW" OMP_TERMUX_RELEASE_BASE="file://$RF" \
		unshare -rm sh -c 'mount --bind /dev/null "$1" 2>/dev/null; exec sh "$2"' _ "${REAL_BUN:-/dev/null}" "$R/install.sh" \
		>/tmp/verify-fresh.log 2>&1
	FRC=$?
else
	echo "  (skip: unshare -rm unavailable, cannot hide a system-wide bun)"
	skipped=1
	skips=$((skips + 1))
fi
if [ "$skipped" = 1 ]; then
	:
elif [ "$FRC" -eq 0 ]; then
	ok "fresh device: bootstrap exits 0"
else
	no "fresh device: bootstrap failed"
	tail -4 /tmp/verify-fresh.log | sed 's|^|       |'
fi
if [ "$skipped" = 0 ]; then
grep -q "installing bun" /tmp/verify-fresh.log && ok "fresh device: installed bun itself" || no "fresh device: no bun"
grep -q "installing omp $V2 (currently none)" /tmp/verify-fresh.log && ok "fresh device: installed omp itself (this repository's newest release)" || no "fresh device: no omp"
grep -q "install -g @oh-my-pi/pi-coding-agent@$V2" "$TF/bun.log" && ok "fresh device: calls the right version" || no "fresh device: wrong bun call"
[ -f "$TF/.bun/install/cache/@oh-my-pi/pi-natives@$V2@@@1/native/pi_natives.android-arm64.node" ] &&
	ok "fresh device: addon lands in the new omp" || no "fresh device: addon missing"
[ -f "$TF/.local/opt/omp-termux/bin/omp-termux" ] && ok "fresh device: tool stays on the device" || no "fresh device: tool not left behind"
fi

chk "install places files atomically (no .part left behind)" \
	"$(find "$T" "$TS" "$TX" "$XR" "$TF" "$TM" -name '*.part.*' 2>/dev/null | wc -l)" "0"

if [ "$fails" -eq 0 ]; then
	rm -rf "$T" "$FB" "$RAW" "$R19" "$R20" "$LOG" "$TW" "$FSW" "$TX" "$FX" "$RX" "$XR" "$TF" "$FF" "$RF" "$FW" "$TM" "$TS" "$FS" "$TF2" \
		/tmp/verify-xdg.log /tmp/verify-bi.log /tmp/verify-fresh.log /tmp/verify-relroot.log /tmp/vmismatch.log /tmp/vfailscratch.log \
		/tmp/v1.log /tmp/v2.log /tmp/v3.log /tmp/v4.log /tmp/v5.log /tmp/v6.log /tmp/v7.log \
		/tmp/vload.log /tmp/vup.log /tmp/vwrong.log /tmp/vahead.log /tmp/vnoarg.log /tmp/vstep.log \
		/tmp/vstale.log /tmp/vstale2.log /tmp/vforce.log /tmp/vcache.log /tmp/vttl.log /tmp/vroots.log \
		/tmp/vws.log /tmp/vwsd.log /tmp/vpath.log /tmp/vkeep.log /tmp/vssh.log /tmp/vssh-install.log \
		/tmp/vssh-status.log /tmp/vssh-status2.log /tmp/v-curl.log /tmp/vcurl-plain.log /tmp/v-bun.log /tmp/vnobin.log \
		/tmp/vstatus-out.log /tmp/vstatus-err.log /tmp/vverify-out.log /tmp/vverify-err.log \
		/tmp/vverbose.log /tmp/vverifyfail.log /tmp/vleftover.log /tmp/vompfail.log \
		/tmp/vask.log /tmp/vdrift-out.log /tmp/vdrift-err.log /tmp/vdrift-install.log /tmp/vpty.log /tmp/vpty-enter.log /tmp/vpty-ro.log /tmp/vpty-again.log \
		/tmp/vpty-direct.log /tmp/v2-out.log /tmp/v2-err.log \
		/tmp/vrc.log /tmp/vdoctor.log /tmp/vdoctor-ok.log \
		/tmp/v404.log /tmp/v403.log /tmp/v5xx.log \
		/tmp/vpar1.log /tmp/vpar2.log /tmp/vreap.log /tmp/vbunfloor.log /tmp/vbunfloor2.log /tmp/vreleasecache.log
else
	echo "  (failed: scene kept under /tmp/verify-*)"
fi
echo
echo "failures: $fails"
[ "$skips" -eq 0 ] || echo "skipped: $skips"
[ "$fails" -eq 0 ]
