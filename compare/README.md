<!-- Part of a modified version of simless. Apache License 2.0, see LICENSE and NOTICE. -->

# Comparing simless with the simulator

`compare.py` runs the same tests of the same commit in simless and in an iOS Simulator, and lists every test whose answer differs. Run it after a new Xcode, macOS or simless version, before you trust a green simless run again.

```sh
python3 -I compare/compare.py compare/example.json \
    --app /path/to/checkout --simless /path/to/simless --store /path/to/results --repeat
```

- It also runs the tests that `.simless.json` marks as simulator-only. For that it takes the marks out of the file while simless runs, and then puts the file back. The rest of the file, such as the isolation and the network block, stays.
- The simulator's result is saved in the store under the commit (and a digest of uncommitted changes). The next run with the same code, Xcode and macOS uses it again. `--simulator run` runs it anyway, and `--simulator saved` never runs it.
- `--repeat` runs the tests that differ once more on both sides. A test that gives two answers is listed as unstable.
- `--only Target/Class/test --suite unit` compares a few tests.
- `--lock <file>` takes turns with other heavy jobs that lock the same file with `lockf`.

## The report

The first list is the dangerous one: tests that pass in simless and fail in the simulator. Then come tests that fail only in simless, tests that are missing, tests that one side skipped, unstable tests, and tests that fail in both. A test with a mark shows the mark's reason. If a marked test gives the same answer in both, the report says that the mark can go.

| Exit code | Meaning |
|---|---|
| 0 | no difference except in marked tests |
| 1 | at least one test without a mark differs |
| 2 | a run cannot be trusted: it was empty, it stopped early, or its results disagree with its exit code or its own count |

A test that is missing on one side is a difference, never a pass. An empty or stopped run gives exit code 2, even when every test that it did run agrees.

## Another app

The config names the suites. For each one: `simless` (what `simless test` gets), `simulator` (the command that runs all of it; `-resultBundlePath` is added), `simulatorSome` and `one` (the command and the argument that run single tests; `{id}` is `Target/Class/test()` and `{method}` the test's name), and `ui` for a UI test target. `leaveOut` names tests that neither side runs, with a reason.

## Tests

`python3 -I compare/test_compare.py` tests how the results are read, on the small files in `samples/`.

## Pictures

`pictures/compare.swift` compares pictures of the same screens, paired by file name. Build it with
`swiftc -O compare/pictures/compare.swift -o <somewhere>/compare`. Per screen it prints these, and saves the two pictures
and their difference side by side:

- `mean`: the average difference of a color channel, 0 to 255
- `off`: percent of the pixels that differ by more than 32 from every pixel within one pixel of them in the other picture;
  `top`, `body` and `bottom` are the same for parts of the screen
- `drift`: how far down simless draws the same content, in points: the largest, and where

It exits 1 when a picture is missing, or with `--max` when a screen's `off` is above it.
