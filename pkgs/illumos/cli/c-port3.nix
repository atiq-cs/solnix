# cli/c-port3.nix -- OCaml and the OCaml tools of the maintainer's workstation (lane port3, 2026-11-26; the list is lane hm4b's
# list of the workstation's missing tools). A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-port1.nix.
# Store-only builds (nativeTools), each with an in-build check that runs the tool on real input. Versions, sources, patches and
# flags are nixpkgs f4a03c0's, pinned by sha256 (equal to nixpkgs' flat or NAR hash, measured); where a recipe departs from
# nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, hostTools, gnupatch, ... }:
let
  inherit (base) diffutils;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # a file of nixpkgs f4a03c0 (a package's own patch), by its sha256
  npFile = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/${p}" sha256;
  # fail unless <file> holds exactly <n> lines matching <fixed string> (an anchor for a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';

  # ocaml (LGPL-2.1 with the OCaml linking exception): the compilers (bytecode and the native amd64 backend, which upstream
  # supports on illumos: configure's x86_64-*-solaris* arm, natdynlink on), the runtime, the standard library, ocamldoc and the
  # tools. 5.4.1, nixpkgs' ocaml-ng.ocamlPackages_5_4 (its ocaml/5.4.nix through generic.nix): unison's archives and wire
  # protocol on the maintainer's workstation come from a unison built on OCaml 5.4.1, and the laptop's must match it. As nixpkgs: -prefix
  # $out, `make defaultentry` (world.opt), `make install` (installopt included), and the include/caml link. --without-zstd:
  # nixpkgs gives configure no zstd, so its .cmt/.cmi are uncompressed; say so instead of leaving it to what pkg-config finds.
  # Departs from nixpkgs where `nix-store --check`, which builds at a scratch out and rewrites only that hash string, would
  # otherwise differ: a digest over bytes that name $out, or a random temp name (hard1 POLICY class (a), measured on x1):
  #   1. Config.bindir and Config.standard_library_default (configure's prefix) are wrapped in Sys.opaque_identity. As plain
  #      string constants the native compiler exports them in config.cmx's approximations, so the CRC of config.cmx (in its
  #      own trailer, in every .cmx and .cmxa that imports Config, and in the globals map of ocamlopt.opt and every other
  #      compiler-libs program) is a digest over text that names $out (nixpkgs 4.14.4's config.cmx names its out twice).
  #      Opaque, the value is the same string at run time and the .cmx carries no copy; the check below fails if any .cmx,
  #      .cmxa or .cmi names $out. config.cmt and config_main.cmt still record the MD5 of config.ml's text (their source
  #      digest), so those two are not installed: they serve only editor tooling that reads compiler-libs' sources.
  #   2. runtime-launch-info embeds the bytecode launcher (stdlib's tmpheader.exe), whose illumos ld DT_CHECKSUM sums bytes
  #      that include its RUNPATH ($out): set to 0 after its strip, as mk-src-pkg's zero-checksum.sh does for every ELF.
  #   3. AS="gcc -c -g0": mk-src-pkg's gcc wrapper adds -g, and with it gcc 15 runs gas with --gdwarf-5, which writes line
  #      info for an assembly file that has none of its own (the startup file and modules without debug events), naming the
  #      random temp file ocamlopt assembles (/tmp/camlstartup<hex>.s). nixpkgs' Linux build assembles with plain `as`, no -g;
  #      the .loc lines ocamlopt -g writes are kept either way. This is ocamlopt's assembler for users too (Config.asm).
  #   4. BUILD_PATH_PREFIX_MAP=/build=$W, the variable OCaml reads (utils/misc.ml) to map the build dir in what it records
  #      (.cmt builddir, -absname locations, bytecode debug cwd), as NixOS's sandbox builds in /build.
  # Check: version and configuration, then a program on four domains, a systhread, a pipe and a backtrace, compiled native
  # and bytecode, and run as a toplevel script.
  ocaml = mkSrcPkg {
    pname = "ocaml"; version = "5.4.1";
    src = { url = "https://caml.inria.fr/pub/distrib/ocaml-5.4/ocaml-5.4.1.tar.xz"; sha256 = "b1e297adc186635540758eb064c7fab025598ae4436f3b9767e5025188b4e0ab"; };
    deps = [ world ]; nativeTools = [ diffutils ] ++ hostTools;
    build = ''
      f=utils/config.generated.ml.in
      ${anchor "$f" 1 "let bindir = {@QS@|@ocaml_bindir@|@QS@}"}
      ${anchor "$f" 1 "let standard_library_default = {@QS@|@ocaml_libdir@|@QS@}"}
      sed -i -e 's/^let bindir = /&Sys.opaque_identity /' -e 's/^let standard_library_default = /&Sys.opaque_identity /' "$f"
      ${anchor "$f" 2 "= Sys.opaque_identity {@QS@|"}
      ${anchor "stdlib/Makefile" 1 "	$(STRIP) $@"}
      sed -i 's|^	$(STRIP) $@$|&; '"$IB"'/elfedit -e "dyn:value DT_CHECKSUM 0" $@|' stdlib/Makefile
      ${anchor "stdlib/Makefile" 1 "/elfedit -e \"dyn:value DT_CHECKSUM 0\" $@"}
      export BUILD_PATH_PREFIX_MAP="/build=$W"
      ./configure -prefix "$out" --without-zstd AS="gcc -c -g0"
      gmake -j''${NIX_BUILD_CORES:-4} defaultentry
      gmake install
      rm "$out/lib/ocaml/compiler-libs/config.cmt" "$out/lib/ocaml/compiler-libs/config_main.cmt"
      mkdir -p "$out/include"; ln -s "$out/lib/ocaml/caml" "$out/include/caml"
      ${chk ''"$out/bin/ocamlc" -config-var asm'' "^gcc -c -g0$"}
      rc=0; grep -rlF "$out" --include='*.cmx' --include='*.cmxa' --include='*.cmi' "$out/lib/ocaml" > "$W/selfref" || rc=$?
      [ "$rc" = 1 ] || { echo "FATAL: ocaml: a .cmx/.cmxa/.cmi names \$out (grep rc $rc), its CRC would follow the out path:" >&2; head "$W/selfref" >&2; exit 1; }
      ${chk ''"$out/bin/ocamlopt" -version'' "^5\\.4\\.1$"}
      ${chk ''"$out/bin/ocamlc" -config | grep -E "^(architecture|system|native_dynlink): " | tr '\n' ' ' '' "^architecture: amd64 system: solaris native_dynlink: true $"}
      mkdir "$W/t"; cd "$W/t"
      cat > t.ml <<'EOF'
      let rec deep n = if n = 0 then failwith "bottom" else 1 + deep (n - 1)
      let () =
        let ds = List.init 4 (fun i -> Domain.spawn (fun () ->
          let s = ref 0 in for k = 1 to 2_000_000 do s := !s + (k mod (i + 2)) done; !s)) in
        let sum = List.fold_left (+) 0 (List.map Domain.join ds) in
        let th = Thread.create (fun () -> Unix.sleepf 0.01) () in Thread.join th;
        let rd, wr = Unix.pipe () in
        ignore (Unix.write_substring wr "ok" 0 2);
        let b = Bytes.create 2 in ignore (Unix.read rd b 0 2);
        Gc.full_major ();
        let bt = try ignore (deep 1000); "none" with Failure _ ->
          if String.length (Printexc.get_backtrace ()) > 0 then "bt" else "nobt" in
        Printf.printf "%d %s %s %s\n" sum (Bytes.to_string b) Sys.os_type bt
      EOF
      "$out/bin/ocamlopt" -g -I +unix -I +threads unix.cmxa threads.cmxa t.ml -o t.opt
      "$out/bin/ocamlc" -g -I +unix -I +threads unix.cma threads.cma t.ml -o t.byte
      for p in ./t.opt ./t.byte; do
        ${chk ''OCAMLRUNPARAM=b "$p"'' "^10000001 ok Unix bt$"}
      done
      ${chk ''printf 'let () = print_endline (string_of_int (List.fold_left (+) 0 [1;2;3]))\n' > s.ml; "$out/bin/ocaml" s.ml'' "^6$"}
      cd "$SRC"
    '';
  };
in {
  inherit ocaml;

  # unison (GPL-3.0-or-later): the bidirectional file synchronizer, 2.54.0 on OCaml 5.4.1 (the version pair the workstation runs:
  # `unison version 2.54.0 (ocaml 5.4.1)`). As nixpkgs' unison with enableX11 = false (the text UI, unison-fsmonitor and the
  # man page; no lablgtk3 GUI): its make, PREFIX=$out, and its fix-ocamlfind-env patch (the build's shell commands keep the
  # environment). No findlib: make_tools.ml uses ocamlfind only to find lablgtk3, and without it looks in the OCaml libdir
  # (none there, so no GUI, as asked). The illumos arms are upstream's: -lsec (ACLs), -lsendfile, and fsmonitor/solaris (FEN
  # on event ports). CWD=.: the OCaml sources are compiled by relative name, so the debug and backtrace file names are
  # ./main.ml and not the build dir (nixpkgs ships /build/source/src/...). Check: version, upstream's own selftest (`make
  # test`), that selftest again against a server over a Unix socket (upstream CI's second run, the wire protocol between
  # two processes), and unison-fsmonitor's handshake.
  unison = mkSrcPkg {
    pname = "unison"; version = "2.54.0";
    src = { url = "https://github.com/bcpierce00/unison/archive/v2.54.0.tar.gz"; sha256 = "0f14154611a2dfebb8c229be85ceda29a750eace4fb75d06e0d43fe5b58a6e87"; };
    deps = [ world ]; nativeTools = [ ocaml gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${npFile "by-name/un/unison/fix-ocamlfind-env.patch" "504272568407a828e79d80a2a66410c02f167cf51ba87d44b3130bba00df9d05"} >&2
      export HOME="$W/home" UNISON="$W/home/.unison"; mkdir -p "$HOME"
      gmake CWD=. PREFIX="$out"
      timeout 600 gmake test CWD=. >&2
      mkdir -m 700 "$W/sock"
      UNISONBACKUPDIR="$W/testbak4" timeout 600 ./src/unison -socket "$W/sock/test.sock" > "$W/server.log" 2>&1 &
      for i in 1 2 3 4 5 6 7 8 9 10; do [ -S "$W/sock/test.sock" ] && break; sleep 1; done
      ${chk ''timeout 600 ./src/unison -ui text -selftest testr3 "socket://{$W/sock/test.sock}/testr4" -killserver'' "^Success :-\\)$"}
      wait
      gmake install CWD=. PREFIX="$out"
      ${chk ''"$out/bin/unison" -version'' "^unison version 2\\.54\\.0 \\(ocaml 5\\.4\\.1\\)$"}
      ${chk ''printf 'VERSION 1\n' | timeout 30 "$out/bin/unison-fsmonitor"'' "^VERSION 1$"}
      [ -s "$out/share/man/man1/unison.1" ] || { echo "FATAL: unison: no man page" >&2; exit 1; }
    '';
  };
}
