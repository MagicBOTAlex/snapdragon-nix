# mkReplacementModule: rebuild in-tree kernel modules out of tree with extra
# patches, so a patch that only touches modular drivers needs no kernel
# rebuild and does not block a kernel bump.
#
# The sources are the kernel's own directories, copied from kernel.src. Every
# kernelPatches hunk for those directories is applied first, so the copy is the
# tree the in-tree module was built from, then the module's own patches (the
# series.nix entries with where = "module:<name>", plus `extraPatches`) on top.
# The .ko files go to lib/modules/<version>/updates/. depmod prefers updates/
# over kernel/, so modprobe loads the replacement, and the NixOS initrd does as
# well: its module closure (makeModulesClosure) resolves modules through
# modprobe on the aggregated tree, extraModulePackages included, and copies
# the file modprobe picked.
#
# Fallback: the stock module stays in the kernel (it must be =m, which the
# build checks through `configFlags`). If any patch no longer applies, has no
# hunk in `dirs` (renamed file), or touches a file outside `dirs` (the module
# would silently miss part of it), the build prints a warning, installs no
# .ko and writes $out/share/replacement-modules/<name>.FAILED with the reason.
# The system then simply uses the stock in-tree module, and the build of the
# whole system does not stop because a patch drifted on a kernel bump.
# A compile error after the patches applied is a real error and fails the
# build as usual. On success, <name>.applied lists the patches. When every
# patch of the module belongs to a disabled group there is nothing to apply:
# the package installs nothing and says so in <name>.SKIPPED, so a disabled
# group needs no special case in the NixOS module.
#
# The stock module is built by the kernel as before, so the fallback is
# there without a kernel rebuild. Modules that the initrd loads get the
# replacement there too, because the initrd's module closure is taken from the
# same aggregated tree (nixpkgs pkgs/build-support/kernel/modules-closure.sh:
# modprobe --show-depends on system.modulesTree, then the chosen file copied).
{ lib, stdenv, kernel, patchutils }:

{
  # package name, and the "module:<name>" tag in patches/series.nix
  name,
  # in-tree directories to copy, relative to the source root
  dirs,
  # header directories under include/ that patches change (e.g.
  # "include/uapi/sound"). They are copied and patched like `dirs` but not
  # built, and the copy's include/ goes first on the include path, so the
  # modules see the patched headers. Only the modules of this package see
  # them, so a header change must not alter anything a stock module shares
  # with them (a struct or constant both sides use).
  headerDirs ? [ ],
  # single files outside `dirs` that the driver includes by a relative path
  # (msm includes ../../../drm_crtc_internal.h, a private header of
  # drivers/gpu/drm). They are copied and patched like `dirs`, not built.
  files ? [ ],
  # the .ko files that are installed (base names, without directory)
  kos,
  # CONFIG_x options of the modules, e.g. [ "BATTERY_QCOM_BATTMGR" ]. Each
  # must be =m in the kernel config (the stock module is the fallback); they
  # are also passed to make, for directories whose Makefile tests them.
  configFlags,
  # series groups left out (snapdragon.kernel.disabledPatchGroups)
  disabledGroups ? [ ],
  # patches that are not in series.nix (paths)
  extraPatches ? [ ],
  # optional Kbuild per directory ({ "drivers/foo" = "obj-m += foo.o"; }),
  # which kbuild reads instead of the directory's Makefile: builds only the
  # listed objects of a directory full of unrelated drivers.
  kbuild ? { },
  # files outside `dirs` that patches may touch without that being a problem
  # (globs relative to the source root, e.g. documentation)
  ignoreOutside ? [ "Documentation/*" "MAINTAINERS" ],
  extraNativeBuildInputs ? [ ],
  # The driver has trace headers with TRACE_INCLUDE_PATH ../../<dir> (msm
  # does). include/trace/define_trace.h includes the header again by that
  # path, relative to its own directory in the kernel source, and the dev
  # output has no driver sources there. With this set, an empty
  # tree/include/trace goes on the include path, from which ../../<dir>
  # reaches the copied directory.
  traceInclude ? false,
  # Also compile once with W=1 -Werror, as a check of the patched code (in-tree
  # code is not always W=1-clean, so off by default). The check does not stop
  # the build: a new kernel or compiler can bring warnings in code we did not
  # touch, and that must not block the system build. A failed check is
  # printed and written to <name>.WARNINGS ("update check" lists it). The
  # installed .ko is always built without W=1 and without -Werror, as the
  # kernel built the stock module (CONFIG_WERROR is off), see buildPhase.
  w1 ? false,
  description ? "${name} (in-tree module rebuilt with local patches)",
}:
let
  series = import ../patches/series.nix;
  where = "module:${name}";
  entries = builtins.filter (
    e: (e.where or "kernel") == where && !(builtins.elem e.group disabledGroups)
  ) series.kernel;
  modulePatches = map (e: e.file) entries ++ extraPatches;
  # kernelPatches entries without a patch only carry config. A patch of this
  # module that the kernel still carries (a kernel built before the patch
  # moved out of it, as when a module is built against the deployed kernel)
  # is left out here, so it is applied once, as a module patch. Patches are
  # matched by file name, because the kernel may come from another checkout
  # of this flake (a patch copied to the store on its own is <hash>-<name>).
  fileName =
    p:
    let
      b = baseNameOf (toString p);
      m = builtins.match "[0-9a-z]{32}-(.*)" b;
    in
    if m == null then b else builtins.head m;
  moduleNames = map fileName modulePatches;
  kernelPatches = builtins.filter (p: !(builtins.elem (fileName p) moduleNames)) (
    map (p: p.patch) (builtins.filter (p: (p.patch or null) != null) kernel.kernelPatches)
  );
  ver = kernel.modDirVersion;
  copyDirs = dirs ++ headerDirs;
  # make argument for the patched header copies, see buildPhase
  hdrArg = lib.optionalString (headerDirs != [ ]) " \"NOSTDINC_FLAGS=$nostdinc\"";
  shareDir = "$out/share/replacement-modules";
  # patchPhase additions for `files`, kept out of the script when it is empty
  # so the other packages' derivations do not change
  filesIncl = lib.optionalString (files != [ ]) ''
    ; for f in ${lib.escapeShellArgs files}; do incl+=(-i "*/$f"); done'';
  filesKeep = lib.optionalString (files != [ ]) ''
    ; for c in ${lib.escapeShellArgs files}; do [ "$f" != "$c" ] || keep=0; done'';
  q = lib.escapeShellArg;
in
stdenv.mkDerivation {
  pname = name;
  version = "${ver}";

  src = kernel.src;
  sourceRoot = ".";
  unpackPhase = ''
    runHook preUnpack
    mkdir tree
    # A directory that a kernel bump moved away is a fallback case too
    # (reported by patchPhase), not a build failure.
    missing=
    for d in ${lib.escapeShellArgs copyDirs}; do
      mkdir -p "tree/$(dirname "$d")"
      if [ -d "$src" ]; then
        cp -r "$src/$d" "tree/$d" || missing="$missing $d"
      else
        tar -xf "$src" -C tree --wildcards --strip-components=1 "*/$d/*" || missing="$missing $d"
      fi
    done
    ${lib.optionalString (files != [ ]) ''
      for f in ${lib.escapeShellArgs files}; do
        mkdir -p "tree/$(dirname "$f")"
        if [ -d "$src" ]; then
          cp "$src/$f" "tree/$f" || missing="$missing $f"
        else
          tar -xf "$src" -C tree --wildcards --strip-components=1 "*/$f" || missing="$missing $f"
        fi
      done
    ''}chmod -R u+w tree
    runHook postUnpack
  '';

  nativeBuildInputs = kernel.moduleBuildDependencies ++ [ patchutils ] ++ extraNativeBuildInputs;
  hardeningDisable = [ "pic" "format" ];

  # The patches are tried on the copy itself, in order: a later patch can
  # depend on an earlier one, so a per-patch --dry-run on the clean tree would
  # not say whether the whole sequence applies. Nothing is built or installed
  # unless all of them went in.
  patchPhase = ''
    runHook prePatch
    failed= skipped= warned=
    fail() { failed="''${failed}$1"$'\n'; echo "replacement module ${name}: $1" >&2; }
    patchName() { basename "$1" | sed 's/^[a-z0-9]\{32\}-//'; }
    incl=(); for d in ${lib.escapeShellArgs copyDirs}; do incl+=(-i "*/$d/*"); done${filesIncl}
    [ -z "$missing" ] || fail "not in the kernel source:$missing"

    ${lib.optionalString (modulePatches == [ ]) ''
      skipped="no patches to apply: every series.nix entry with where = \"${where}\" is in a disabled group (or there is none)"
      echo "replacement module ${name}: $skipped" >&2
    ''}
    # The kernel's own patches, as far as they touch these directories.
    for p in ${lib.escapeShellArgs (map (p: "${p}") kernelPatches)}; do
      filterdiff "''${incl[@]}" "$p" > hunk.patch
      [ -s hunk.patch ] || continue
      echo "kernel patch: $p"
      patch -p1 -d tree --forward --batch --no-backup-if-mismatch < hunk.patch \
        || fail "kernel patch $(patchName "$p") does not apply to the copied directories"
    done

    # The module's own patches.
    for p in ${lib.escapeShellArgs (map (p: "${p}") modulePatches)}; do
      echo "module patch: $p"
      outside=$(lsdiff --strip=1 "$p" | while read -r f; do
        keep=1
        for d in ${lib.escapeShellArgs copyDirs}; do case "$f" in "$d"/*) keep=0 ;; esac; done${filesKeep}
        for g in ${lib.escapeShellArgs ignoreOutside}; do case "$f" in $g) keep=0 ;; esac; done
        [ $keep = 0 ] || echo "$f"
      done)
      [ -z "$outside" ] || fail "$(patchName "$p") also changes $(echo $outside), outside ${toString (copyDirs ++ files)}"
      filterdiff "''${incl[@]}" "$p" > hunk.patch
      if [ ! -s hunk.patch ]; then
        fail "$(patchName "$p") has no hunk in ${toString (copyDirs ++ files)}"
        continue
      fi
      patch -p1 -d tree --forward --batch --no-backup-if-mismatch < hunk.patch \
        || fail "$(patchName "$p") does not apply"
    done

    if [ -z "$failed$skipped" ]; then
      ${lib.concatStrings (
        lib.mapAttrsToList (d: text: ''
          printf '%s\n' ${q text} > tree/${q d}/Kbuild
        '') kbuild
      )}
      printf 'obj-m += %s/\n' ${lib.escapeShellArgs dirs} > tree/Kbuild
    fi
    runHook postPatch
  '';

  # The kernel's -C/M= external module build, with the kernel's own make
  # flags (kernel.commonMakeFlags: the unwrapped compiler, linker and
  # binutils the kernel itself was built with, ARCH and CROSS_COMPILE). The
  # nixpkgs cc wrapper would add its own flags (leaf frame pointers, for
  # one), and then the module would not be compiled like the stock one.
  # With the kernel's flags a module whose patches the kernel already carries
  # has the same .text, .data and .rodata as the stock module, which is how
  # this was checked. Only .modinfo differs: modpost does not mark an M=
  # build intree, so loading it taints the kernel with O, as any module from
  # boot.extraModulePackages does.
  kmake = [
    "-C" "${kernel.dev}/lib/modules/${ver}/build"
  ]
  ++ (kernel.commonMakeFlags or [
    "ARCH=${stdenv.hostPlatform.linuxArch}"
  ] ++ lib.optional (stdenv.hostPlatform != stdenv.buildPlatform) "CROSS_COMPILE=${stdenv.cc.targetPrefix}")
  ++ map (c: "CONFIG_${c}=m") configFlags;

  # The stock module is the fallback, so it has to exist: each option must be
  # =m in the kernel config. Checked even when the patches failed.
  configurePhase = ''
    runHook preConfigure
    for c in ${lib.escapeShellArgs configFlags}; do
      grep -qx "CONFIG_$c=m" ${kernel.dev}/lib/modules/${ver}/build/.config || {
        echo "mkReplacementModule ${name}: CONFIG_$c is not =m in the kernel config," >&2
        echo "so there would be no stock module to fall back to." >&2
        exit 1
      }
    done
    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild
    # No -Werror here: the kernel builds the stock module without it, and a
    # warning that a kernel or compiler bump brings into in-tree code must not
    # fail the system build. The W=1 check below adds -Werror for itself.
    # -Wno-missing-include-dirs: the jglathe tree adds -I ubuntu/include,
    # which the dev output lacks. -fmacro-prefix-map: __FILE__ of a kernel
    # header is then include/..., as in the stock module, instead of the
    # dev output's store path. -fmacro-prefix-map=./= : kbuild puts the
    # module's directory on the include path as ./<dir> (ccflags -I $(src)
    # in msm), so __FILE__ of a header found there would read ./<dir>/...
    # instead of <dir>/... as in the stock module (WARN_ON in msm_kms.h).
    kcflags="-Wno-missing-include-dirs -fmacro-prefix-map=${kernel.dev}/lib/modules/${ver}/source/= -fmacro-prefix-map=./="${lib.optionalString (headerDirs != [ ]) ''

      # The patched header copies (headerDirs) must come before the kernel's
      # include/. kbuild puts NOSTDINC_FLAGS ahead of LINUXINCLUDE in every
      # compile, and a make variable on the command line replaces the top
      # Makefile's value (only -nostdinc), so -nostdinc is passed again.
      # -fmacro-prefix-map keeps __FILE__ of such a header include/... too.
      nostdinc="-nostdinc -I$PWD/tree/include"
      kcflags="$kcflags -fmacro-prefix-map=$PWD/tree/="''}${lib.optionalString traceInclude ''

      # See traceInclude. The prefix map makes __FILE__ of such a header
      # include/trace/../../<dir>/..., as in the stock build.
      mkdir -p tree/include/trace
      kcflags="$kcflags -I$PWD/tree/include/trace${lib.optionalString (headerDirs == [ ]) " -fmacro-prefix-map=$PWD/tree/="}"''}
    if [ -z "$failed$skipped" ]; then
      ${lib.optionalString w1 ''
        # W=1 is only a check. It also defines KBUILD_EXTRA_WARN1 and adds
        # flags that change code generation slightly (stack slot order in
        # qcom-iris), so the objects are thrown away and built again the
        # way the kernel built the stock module.
        # A failure here is reported, not fatal (see the w1 argument).
        if ! make -j$NIX_BUILD_CORES $kmake${hdrArg} M="$PWD/tree" KCFLAGS="$kcflags -Werror" W=1 modules 2>&1 | tee w1.log; then
          warned=$(grep -E 'error:' w1.log | head -n 20 || true)
          warned="W=1 -Werror check failed; built without it, as the stock module is:"$'\n'"$warned"
          echo "WARNING: replacement module ${name}: $warned" >&2
        fi
        make $kmake${hdrArg} M="$PWD/tree" clean
      ''}
      make -j$NIX_BUILD_CORES $kmake${hdrArg} M="$PWD/tree" KCFLAGS="$kcflags" modules
    fi
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p ${shareDir}
    if [ -n "$skipped" ]; then
      printf '%s\n' "$skipped" > ${shareDir}/${name}.SKIPPED
    elif [ -n "$failed" ]; then
      printf '%s' "$failed" > ${shareDir}/${name}.FAILED
      echo "WARNING: replacement module ${name} NOT installed; the stock in-tree module is used." >&2
      echo "         Reason(s), also in ${shareDir}/${name}.FAILED:" >&2
      printf '%s' "$failed" | sed 's/^/           /' >&2
    else
      for k in ${lib.escapeShellArgs kos}; do
        f=$(find tree -name "$k" -type f | head -n1)
        [ -n "$f" ] || { echo "mkReplacementModule ${name}: $k was not built" >&2; exit 1; }
        install -Dm444 "$f" "$out/lib/modules/${ver}/updates/$k"
      done
      printf '%s\n' ${lib.escapeShellArgs (map baseNameOf (map toString modulePatches))} \
        > ${shareDir}/${name}.applied
      [ -z "$warned" ] || printf '%s\n' "$warned" > ${shareDir}/${name}.WARNINGS
    fi
    runHook postInstall
  '';

  passthru = {
    inherit modulePatches dirs kos;
    replacementModule = true;
  };

  meta = {
    inherit description;
    license = lib.licenses.gpl2Only;
    platforms = [ "aarch64-linux" ];
  };
}
