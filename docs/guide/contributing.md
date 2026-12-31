# Contributing

## Testing

### Unit Tests

The tests in `test/unit` check the actions and providers of the rules, and build and run small programs:

```bash
bazel test //test/unit/...
```

### Integration Tests

Three tests run a second Bazel in a project of its own. They are tagged `manual`, so name them:

```bash
bazel test //test/integration:basic_test //test/integration:flang_version_test //test/integration:own_toolchain_test
```

`e2e/smoke` is the module that a Bazel registry tests:

```bash
cd e2e/smoke
bazel test //...
```

### Examples

The `examples/` directory is a separate Bazel module that imports `rules_fortran`. The wasm32 targets need `--config=wasm`; without it Bazel skips them.

```bash
cd examples
bazel test //basic:all //blas:all //interop:all //omp:all
bazel test --config=wasm //wasm:hello_wasm_test //wasm:full_wasm_test //wasm:omp_hello_wasm_test
```

### What CI Runs

- the unit tests, the integration tests, the smoke module and the examples, on 5 hosts x 3 Bazel versions. `flang_version_test` downloads a second compiler, so it runs with Bazel 9 alone
- once a week the Netlib LAPACK suite, on Linux x86_64 with and without `-c opt` and on Linux ARM64 with `-c opt`

## License Lines

A source file that you add or edit starts with two lines, the copyright line of `NOTICE` and the license:

```python
# Copyright 2025-2026 Minseo Park and contributors
# SPDX-License-Identifier: Apache-2.0
```

A file from another project keeps its own notice at the top. A line below it says that we changed the file.

## Documentation

The API reference comes from the docstrings of the rules. To see the site locally:

```bash
bazel build //docs:rules_doc
cp -f bazel-bin/docs/rules.md docs/reference/api.md
cd docs
npm install
npm run docs:dev
```
