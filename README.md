# control-claude

Ask Claude questions from Haskell.

```haskell
import Control.Claude

main :: IO ()
main = putStrLn (claude "Name a Haskell typeclass.")
```

`control-claude` sends your prompt to Claude through the
[Anthropic Messages API](https://docs.anthropic.com/en/api/messages) and gives
you the reply as a `String`.

- [Installation](#installation)
- [Check that it works](#check-that-it-works)
- [API keys](#api-keys)
- [Usage](#usage)
- [Errors](#errors)
- [Reading the documentation](#reading-the-documentation)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)
- [Development](#development)

---

## Installation

You need **GHC 9.6 or newer** and **cabal-install 3.10 or newer**. The easiest
way to get both is [GHCup](https://www.haskell.org/ghcup/). On Debian/Ubuntu,
`sudo apt install ghc cabal-install` also works.

> **Windows on ARM (Snapdragon):** GHC has no native Windows-on-ARM build.
> Use WSL (Debian or Ubuntu) and follow the Linux instructions inside it.
> Clone the repository into your Linux home directory (`~`), not under
> `/mnt/c/...`: building on the Windows drive is slow and, on some WSL
> versions, unreliable. Run `wsl --update` first if you haven't recently.

There are three ways to use the library. If you just want to try it, use
Option A.

### Option A: try it without installing (`cabal repl`)

```bash
git clone https://github.com/RadinKhalaj/HaskellControlClaude.git
cd HaskellControlClaude
cabal update
cabal repl
```

The first run downloads and builds the dependencies, which takes a few
minutes. You then get a `ghci>` prompt with `Control.Claude` loaded. Nothing
is installed outside the repository folder.

### Option B: install system-wide

After this, plain `ghc` and `ghci` can `import Control.Claude` from any
directory, no project needed.

```bash
git clone https://github.com/RadinKhalaj/HaskellControlClaude.git
cd HaskellControlClaude
cabal update
cabal install --lib .
```

Check that it worked:

```console
$ ghci
ghci> import Control.Claude
ghci> :t claude
claude :: String -> String
```

`cabal install --lib` registers the package in GHC's default environment file
(`~/.ghc/<arch>-<os>-<ghc-version>/environments/default`). It's per GHC
version, so if you upgrade GHC, run the install again.

**Updating** after `git pull`:

```bash
cabal install --lib . --force-reinstalls
```

### Option C: use it in a cabal project

Add `control-claude` to your package's `build-depends`:

```cabal
executable my-app
  build-depends: base, control-claude
```

Then tell cabal where to find it in your `cabal.project`:

```cabal
packages: .

source-repository-package
  type: git
  location: https://github.com/RadinKhalaj/HaskellControlClaude.git
  -- replace with a commit hash from this repository
  tag: <commit-sha>
```

---

## Check that it works

You can check the whole path to the API (network, TLS, request, error
handling) **without a key and without spending anything**, by sending a fake
key. In `ghci` (from Option A or B):

```console
ghci> import Control.Claude
ghci> claudeWithKeyIO "sk-ant-fake" "hi"
Left (ApiError 401 "authentication_error" "invalid x-api-key")
```

That `401` means everything works: the request reached Anthropic, and the
only thing missing is a real key. If you see something else:

| You see                    | Meaning                                            |
|----------------------------|----------------------------------------------------|
| `Left (HttpError ...)`     | No connection to `api.anthropic.com`: check your network, proxy or firewall. |
| `Could not find module`    | The package isn't installed; see [Troubleshooting](#troubleshooting). |

Then, with a real key set (see the next section), ask a real question:

```console
ghci> claudeIO "Name a Haskell typeclass." >>= either print putStrLn
Functor
```

(Claude's exact wording will vary.)

---

## API keys

Every request needs an Anthropic API key. Requests are billed to the account
that owns the key.

### 1. Get a key

Create one in the Anthropic Console:
<https://console.anthropic.com/settings/keys>. Keys start with `sk-ant-`.

### 2. Give the key to the library

There are two ways. Pick whichever suits your program.

#### Way 1: the `ANTHROPIC_API_KEY` environment variable

`claude`, `claudeIO` and `envFromEnvironment` read the key from
`ANTHROPIC_API_KEY`.

**Linux / macOS / WSL (bash or zsh)**: for the current terminal only:

```bash
read -rs ANTHROPIC_API_KEY && export ANTHROPIC_API_KEY
```

`read -rs` lets you paste the key without it appearing on screen or in your
shell history. To set it permanently, add this line to `~/.bashrc` (or
`~/.zshrc`) and open a new terminal:

```bash
export ANTHROPIC_API_KEY=sk-ant-...
```

The `export` matters: without it, programs you start (including `ghci`) won't
see the variable.

**Windows PowerShell**: current window only:

```powershell
$env:ANTHROPIC_API_KEY = "sk-ant-..."
```

Permanently, for new windows:

```powershell
setx ANTHROPIC_API_KEY "sk-ant-..."
```

**Check it's set** without printing it:

```bash
[ -n "$ANTHROPIC_API_KEY" ] && echo set || echo missing
```

> `claude` and `claudeIO` read the variable **once**, the first time either is
> used, and remember it. If you set the key after starting `ghci`, restart
> `ghci` or use `claudeWithKey` instead.

#### Way 2: pass the key as an argument

Use this when your program gets the key from somewhere else: a config file, a
secrets manager, or your own end user.

```haskell
import Control.Claude

main :: IO ()
main = do
  key <- readFile "/path/to/my/key.txt"       -- or however you load it
  putStrLn (claudeWithKey (trim key) "Name a Haskell typeclass.")
  where trim = takeWhile (`notElem` "\r\n")
```

`claudeWithKey`, `claudeWithKeyIO` and `newEnv` all take the key as an
argument. They don't read `ANTHROPIC_API_KEY` at all, so different keys can be
used side by side in one program.

### 3. Keep the key safe

- **Never commit a key to git.** Don't put it in source files. If you keep it
  in a file, add that file to `.gitignore`. This library does not read
  `.env` files.
- If a key leaks, delete it in the Console and create a new one.
- The library sends the key only in the `x-api-key` request header. `Env` has
  no `Show` instance, and error values never include the request, so the key
  can't end up in your logs through this library.

---

## Usage

### Which function to use

|                                       | key from `ANTHROPIC_API_KEY`        | key passed as an argument    |
|---------------------------------------|-------------------------------------|------------------------------|
| **pure-looking**, throws on error     | `claude`                            | `claudeWithKey`              |
| **IO**, errors as `Either`            | `claudeIO`                          | `claudeWithKeyIO`            |
| **IO**, choose model and reply length | `envFromEnvironment` + `askClaude`  | `newEnv` + `askClaude`       |

```haskell
claude          ::           String -> String
claudeWithKey   :: String -> String -> String

claudeIO        ::           String -> IO (Either ClaudeError String)
claudeWithKeyIO :: String -> String -> IO (Either ClaudeError String)

newEnv             :: String -> IO Env
envFromEnvironment :: IO Env
askClaude          :: Env -> String -> IO (Either ClaudeError String)
```

### Quick experiments: `claude`

```console
ghci> import Control.Claude
ghci> putStrLn (claude "Explain Functor in one sentence.")
```

`claude` and `claudeWithKey` look pure but make a network request when their
result is first used. They're great in GHCi. In real programs, prefer the IO
versions, because:

- the request happens when the result is *used*, not where you wrote the call;
- Claude can answer the same prompt differently, but GHC may reuse one answer
  for identical calls;
- errors are thrown as exceptions instead of returned as values.

### Real programs: `claudeIO` / `claudeWithKeyIO`

```haskell
import Control.Claude

main :: IO ()
main = do
  result <- claudeIO "Name a Haskell typeclass."
  case result of
    Right reply -> putStrLn reply
    Left err    -> putStrLn ("Request failed: " <> show err)
```

### Choosing the model and reply length: `Env` + `askClaude`

By default requests use `claude-sonnet-5-5` with a limit of 16000 tokens per
reply. To change that, make an `Env` and adjust its fields:

```haskell
import Control.Claude

main :: IO ()
main = do
  env <- envFromEnvironment          -- or: newEnv key
  let opus = env { envModel = "claude-opus-5-5", envMaxTokens = 4000 }
  r <- askClaude opus "Prove that Maybe is a Monad."
  either print putStrLn r
```

| Field          | Default                     | Meaning                                         |
|----------------|-----------------------------|-------------------------------------------------|
| `envModel`     | `"claude-sonnet-5-5"`       | Which model answers.                            |
| `envMaxTokens` | `16000`                     | Longest allowed reply; longer replies are cut off. |
| `envBaseUrl`   | `"https://api.anthropic.com"` | Only change this to go through a proxy.       |

Create an `Env` once and reuse it for many requests; it holds a connection
pool and is safe to share between threads.

---

## Errors

Every failure is a `ClaudeError`:

| Constructor              | What happened                                   | What to do |
|--------------------------|--------------------------------------------------|------------|
| `MissingApiKey`          | No key: variable unset/empty, or `""` passed.    | See [API keys](#api-keys). |
| `ApiError status ty msg` | The API rejected the request.                    | See below. |
| `HttpError msg`          | No answer: no network, DNS, TLS, or 10-min timeout. | Check your connection; retry. |
| `Refused`                | Claude declined to answer this prompt.           | Rephrase the prompt. |
| `InvalidUrl url why`     | `envBaseUrl` isn't a valid URL.                  | Fix `envBaseUrl`. |
| `DecodeError msg`        | The reply couldn't be read.                      | A bug in this library; please report it. |

Common `ApiError`s:

| Status | Type                    | Usual cause                                   |
|--------|-------------------------|-----------------------------------------------|
| 400    | `invalid_request_error` | Unknown model name, or a bad setting.         |
| 401    | `authentication_error`  | Wrong, mistyped or deleted key.               |
| 403    | `permission_error`      | The key can't use this model or feature.      |
| 429    | `rate_limit_error`      | Too many requests; wait and retry.            |
| 529    | `overloaded_error`      | The API is busy; wait and retry.              |

The IO functions return errors as `Left`. `claude` and `claudeWithKey` throw
them; catch with `Control.Exception.try`:

```haskell
{-# LANGUAGE ScopedTypeVariables #-}

import Control.Claude
import Control.Exception (evaluate, try)

main :: IO ()
main = do
  r <- try (evaluate (length reply) >> pure reply)
  case r of
    Right text                 -> putStrLn text
    Left (ApiError 401 _ _)    -> putStrLn "Check your API key."
    Left (err :: ClaudeError)  -> print err
  where reply = claude "Hello"
```

(`evaluate (length reply)` forces the request to happen inside `try`.)

---

## Reading the documentation

Every exported function and type has documentation.

**In GHCi**, after installing with `cabal install --lib`:

```console
ghci> import Control.Claude
ghci> :doc claude
ghci> :doc ClaudeError
ghci> :browse Control.Claude
```

**As HTML**, from the repository:

```bash
cabal haddock --open
```

---

## Troubleshooting

**`Could not find module 'Control.Claude'`**
The package isn't installed for the GHC you're running. Run
`cabal install --lib .` in the repository, and check `ghc --version` matches
the GHC you installed with.

**`Can't find any documentation for Control.Claude` (from `:doc`)**
You installed an older build. Run `cabal install --lib . --force-reinstalls`.

**`MissingApiKey` even though I set the key**
- Did you `export` it? `ANTHROPIC_API_KEY=...` without `export` isn't visible
  to programs.
- Did you set it in the same terminal (or a new one, after editing
  `~/.bashrc` or running `setx`)?
- Was `ghci` already running? `claude` reads the variable once; restart `ghci`.

**`ApiError 401 "authentication_error" ...`**
The key is wrong or deleted. Copy it again from the Console; watch for
trailing spaces or newlines if you read it from a file.

**`cabal install --lib` says the package already exists**
Add `--force-reinstalls`.

**`cabal update` says `Local file corrupted` or `short tar trailer`**
cabal's downloaded package list is damaged. Delete it and download again:

```bash
rm -rf ~/.cache/cabal/packages/hackage.haskell.org
cabal update
```

**WSL: the build stops partway, WSL restarts, or files show up empty**
This is a WSL problem, not a problem with this library. From PowerShell, run
`wsl --shutdown` and then `wsl --update`. Make sure the repository is in your
Linux home directory (`~`), not under `/mnt/c/...`. If it still happens,
restart Windows.

---

## Limitations

This is version 0.1:

- One prompt per call. There's no conversation history yet, so Claude doesn't
  remember earlier calls.
- Only the reply text is returned, not token usage or other metadata.
- No streaming; you get the reply when it's complete.
- No tool use yet.

The modules `Control.Claude.Types`, `Control.Claude.Client` and
`Control.Claude.Tools` exist but are empty placeholders for these features.

---

## Development

```bash
cabal build all     # build library and tests, -Wall clean
cabal test          # run the test suite (no network or API key needed)
cabal repl          # GHCi with your working copy loaded; :r reloads changes
cabal haddock       # build HTML docs
```

`cabal test` only checks behaviour that needs no network, such as rejecting
an empty key. It does **not** contact the API, so a passing test suite doesn't
show that requests work. For that, use the fake-key check in
[Check that it works](#check-that-it-works).

Tested with GHC 9.6.6 and cabal-install 3.10.3 on Debian (WSL, aarch64).

To try your local changes in a plain `ghci` outside the repository, reinstall:

```bash
cabal install --lib . --force-reinstalls
```
