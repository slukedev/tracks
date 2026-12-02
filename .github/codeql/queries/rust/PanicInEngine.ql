/**
 * @name Panic in engine code
 * @description The engine runs inside the iPhone, Mac and Android apps through UniFFI. A panic
 *              there takes the whole app down (or, across FFI, aborts it), so library code
 *              returns errors instead of calling `unwrap`, `expect`, `panic!`, `todo!`,
 *              `unimplemented!` or `unreachable!`. Tests, benchmarks and examples may panic.
 * @kind problem
 * @problem.severity warning
 * @precision high
 * @id rust/tracks/panic-in-engine
 * @tags reliability
 *       external/cwe/cwe-248
 */

import rust

/**
 * Test code by the conventions the engine follows: integration tests, benchmarks and examples
 * in their own folders, `#[cfg(test)] mod tests` (or `*_tests`) inside a crate, and `#[test]`
 * functions. CodeQL's Rust library doesn't expose the name inside `cfg(...)`, so the module
 * name stands in for it.
 */
predicate isTestCode(AstNode n) {
  n.getLocation().getFile().getRelativePath().regexpMatch("(.*/)?(tests|benches|examples)/.*")
  or
  n.getLocation().getFile().getBaseName() = ["tests.rs", "test.rs"]
  or
  exists(Module m | m = n.getParentNode*() | m.getName().getText().regexpMatch("tests?|.*_tests"))
  or
  exists(Function f, Attr a |
    f = n.getParentNode*() and
    a = f.getAnAttr() and
    a.getMeta().(PathMeta).getPath().getText() = ["test", "tokio::test"]
  )
}

/** The engine's own crates; `uniffi-bindgen` is a build tool, not shipped code. */
predicate isShippedEngineCode(AstNode n) {
  n.getLocation().getFile().getRelativePath().regexpMatch("(.*/)?crates/tracks-[a-z-]+/src/.*")
}

from AstNode panic, string what
where
  (
    what = panic.(MethodCallExpr).getIdentifier().getText() and what = ["unwrap", "expect"]
    or
    what = panic.(MacroCall).getPath().getText() + "!" and
    what = ["panic!", "todo!", "unimplemented!", "unreachable!"]
  ) and
  not panic.isFromMacroExpansion() and
  isShippedEngineCode(panic) and
  not isTestCode(panic)
select panic, "`" + what + "` in engine code can crash the app; return an error instead."
