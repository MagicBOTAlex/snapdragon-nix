# Version guard for the patched userspace programs in this directory.
#
# Each of them records the nixpkgs version its patch or override was made for
# (patchedFor). When nixpkgs moves to another version the result is still
# built with the patch, so a patch that no longer applies fails the build
# loudly; this only adds an evaluation warning that names the package, both
# versions and what to check, so a patch that still applies but no longer
# does the right thing is not missed. Update patchedFor once checked.
{ lib }:
{
  name,
  package,
  patchedFor,
  check,
  # the file that holds patchedFor
  where ? "pkgs/${name}",
}:
lib.warnIf (package.version != patchedFor)
  "snapdragon-nix: ${name} was made for ${package.pname or name} ${patchedFor}, nixpkgs now has ${package.version}. ${check} Then set patchedFor in ${where}."
