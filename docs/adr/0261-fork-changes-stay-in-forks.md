---
status: accepted
date: 2026-12-21
---

# ADR-0261: A change to another project's code is a commit on OSMates' fork of it, stays in the fork, and the build takes that commit

## Context

- [ADR-0183](0183-third-party-changes-in-forks.md) moved each change to another project's code from a patch file to a
  commit on a fork in the `osmates` GitHub organization, and had each change go upstream as a request too, with a
  branch of its own on the fork.
- Requests wait long and may not be taken: virglrenderer's !1713 to !1719, sent on 2026-11-11, are still open, and
  DXMT takes no code an agent wrote. Most of Mesa's were never sent, and their branches fell behind the commits
  OSMates ships. A branch for each request is work that buys nothing the fork's `osmates` branch does not already give.
- One component is different. The Windows 2D driver `viogpudo` ships as part of virtio-win, which Red Hat signs. A
  change kept only in the fork reaches no guest, because the app installs Red Hat's signed package, so that change has
  to go upstream.
- [ADR-0087](0087-open-source-notices-and-sbom.md) point 2 makes `component.json` the one place for a component's
  facts, which the build scripts and the SBOM read.
- SPDX 2.3 has a package's `originator`, for when the package came from someone other than its supplier, and the
  relationship `DESCENDANT_OF`, "same lineage but postdates". The package URL type `github` names a repository and a
  commit.
- GitHub serves `https://github.com/<owner>/<repository>/archive/<commit>.tar.gz` for any commit of a public
  repository, and its tar header names the commit.

## Decision

1. **The fork.** A change to another project's code is a commit on its fork in the `osmates` GitHub organization, named
   as upstream names the project. The fork's `main` mirrors upstream's default branch. Its `osmates` branch is upstream
   at one commit plus the commits OSMates carries. A change gets no branch of its own.
2. **OSMates' own changes stay in the fork.** OSMates sends no merge request or pull request for them. Each commit is
   one small change, signed, with its test in upstream's suite. Where that suite can't reach the code, the component's
   README names the test that does: Khronos' conformance run for Mesa, which keeps no tests of KosmicKrisp, and an
   OSMates host test that drives the render server for virglrenderer's `src/venus`. The one exception is virtio-win:
   Red Hat signs its Windows drivers and the app installs that signed package, so a change to its code reaches a guest
   only once upstream takes it. Those changes go upstream, as pull request 1767 does. The requests sent before
   2026-12-21, virglrenderer's !1713 to !1719, stay open with their branches until upstream closes them.
3. **Other people's changes.** A request someone else has open upstream is taken when OSMates needs it, with its
   commits as the request has them, rebased, their author kept and a line that says where they come from. While it is
   open, an update takes its newer commits, and a commit is dropped when the request lands. Code taken from another
   fork comes in under its license, with its copyright lines.
4. **The pin.** The component's `version` is the commit at the head of `osmates`, `source.url` GitHub's archive of that
   commit and `source.sha256` the archive's digest. The build downloads it, checks the digest and builds it as it is.
5. **The manifest.** `component.json` has `fork`: the fork's `repository` and `branch`, and its `upstream`: the
   `supplier`, `repository`, `branch`, the `commit` the branch is on, and the package URL without a version. A forked
   component's `supplier` is OSMates' own, `Organization: TablePro` as for the app, its `purl` the fork's
   `pkg:github/osmates/<repository>` and its `homepage` upstream's. Loading a manifest fails when it has a fork without
   a commit as its version or without the archive's SHA-256.
6. **The SBOM.** A forked component's package has upstream's supplier as its `originator` and a comment that names the
   branch and the upstream commit. A package `SPDXRef-Upstream-<id>` is upstream's commit, with upstream's supplier,
   `git+<repository>@<commit>` as its download location and its package URL, and the component is `DESCENDANT_OF` it.
   Nothing of OSMates relates to that package, so Help > Acknowledgments lists the fork alone, and the license policy
   judges what OSMates carries, the fork.
7. **No patch files.** No component carries a `patches` folder and no script applies one. `ComponentManifestTests`
   fails when a folder has one.
8. **An update.** Upstream's `main` is taken regularly, so each step stays small. The fork's `main` moves to upstream's
   head and `osmates` is rebased onto it, or merges it while a side branch builds on `osmates`. A commit upstream took
   is dropped: `git rebase` drops it when upstream has the same change, and the agent when it landed in another form.
   Before the branch is pushed, the head it replaces is tagged `pinned/<commit>`, so GitHub keeps serving the archive
   releases built. Then `version`, `source`, `fork.upstream.commit` and the component's README are updated, the
   component is built and its tests and the host tests run.

## Consequences

- OSMates maintains its changes for as long as it needs them. Each update carries all of them, and a conflict in one is
  OSMates' to solve.
- Small commits with their tests keep that bounded: git stops at the one change that no longer applies, and its test
  says whether the fix holds.
- A fix ships with the next pin. It waits for no review upstream, and gets none, but for virtio-win, whose signed
  package the app installs.
- The SBOM says OSMates supplies the component and that it comes from upstream, at a commit it names. A scanner that
  matches by package URL finds both the fork and upstream.
- The fork stays public, as the build and anyone rebuilding a release download its archive. A rebase rewrites
  `osmates`, so every commit a release built stays under a tag or on the branch.
- The build needs github.com for each forked component.
- `ThirdParty/README.md` lists the forks. Every other component builds as its upstream ships it, and a change to one
  starts its fork the same way.

## Alternatives

- **Each change as a request upstream too.** The rule under [ADR-0183](0183-third-party-changes-in-forks.md): a second
  branch to keep in step with `osmates` for each change, and a wait whose end OSMates can't set.
- **Patch files with DEP-3 headers.** What OSMates had until 2026-11-12: regenerated at each update, with no history to
  rebase.
- **The branches of other people's requests as pins.** Each holds one change and is rewritten as review asks; the build
  needs one tree with all of them.
- **Applying requests' diffs from GitLab at build time.** A diff changes as its request is updated, so a build would
  not be repeatable.
- **A submodule or subtree of the fork in this repository.** Every other component is an archive pinned by digest; a
  submodule brings the project's history into every clone, and a subtree copies upstream's code into this repository.
