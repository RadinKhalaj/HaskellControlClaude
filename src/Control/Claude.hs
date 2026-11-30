{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Control.Claude
Description : Ask Claude a question from Haskell
Stability   : experimental

Send a prompt to Claude through the Anthropic Messages API
(@POST https:\/\/api.anthropic.com\/v1\/messages@) and get the reply back as
a 'String'.

= Quick start

Put your API key in the environment (get one at
<https://console.anthropic.com/settings/keys>):

> export ANTHROPIC_API_KEY=sk-ant-...

Then:

> import Control.Claude
>
> main :: IO ()
> main = putStrLn (claude "Name a Haskell typeclass.")

= Choosing a function

There are three levels, from most convenient to most explicit:

+-----------------------+--------------------------+---------------------------+
|                       | key from                 | key passed as an argument |
|                       | @ANTHROPIC_API_KEY@      |                           |
+=======================+==========================+===========================+
| pure-looking,         | 'claude'                 | 'claudeWithKey'           |
| throws on error       |                          |                           |
+-----------------------+--------------------------+---------------------------+
| 'IO', errors as       | 'claudeIO'               | 'claudeWithKeyIO'         |
| 'Either'              |                          |                           |
+-----------------------+--------------------------+---------------------------+
| 'IO', full control    | 'envFromEnvironment' +   | 'newEnv' + 'askClaude'    |
| over model and limits | 'askClaude'              |                           |
+-----------------------+--------------------------+---------------------------+

For anything beyond experiments in GHCi, prefer the 'IO' functions: they
make it obvious when a request happens and let you handle errors as values.

= API keys

* 'claude' and 'claudeIO' read @ANTHROPIC_API_KEY@ /once/, the first time
  either of them is used. Changing the variable afterwards (for example with
  'System.Environment.setEnv') has no effect on them; use 'claudeWithKey' or
  'newEnv' instead.
* 'claudeWithKey', 'claudeWithKeyIO' and 'newEnv' take the key as an
  argument, so your program can load it from wherever it likes: a config
  file, a secrets manager, or the end user.
* The key is only ever sent in the @x-api-key@ request header. 'Env' has no
  'Show' instance and errors never include the request, so a key cannot leak
  through @print@, logs or exception messages.

= Errors

Every failure is a 'ClaudeError'. The 'IO' functions return it as a 'Left';
'claude' and 'claudeWithKey' throw it as an exception, which you can catch
with 'Control.Exception.try' or 'Control.Exception.catch'.

= Model and defaults

Requests use 'defaultModel' (@claude-sonnet-5-5@) and @max_tokens = 16000@.
Change either per 'Env':

> env <- newEnv key
> askClaude env { envModel = "claude-opus-5-5", envMaxTokens = 4000 } "Hello"

= Limitations (v0.1)

* One prompt per call; there is no conversation history yet.
* Only the text of the reply is returned; token usage is not exposed yet.
* No streaming. TODO(v0.2): server-sent events.
-}
module Control.Claude
  ( -- * Pure-looking calls
    -- | Convenient in GHCi and small scripts. These hide 'IO' behind
    -- 'unsafePerformIO'; see 'claude' for what that means.
    claude
  , claudeWithKey
    -- * IO calls
    -- | The same requests with explicit 'IO' and errors returned as values.
  , claudeIO
  , claudeWithKeyIO
  , askClaude
    -- * Configuration
  , Env (..)
  , newEnv
  , envFromEnvironment
  , defaultModel
    -- * Errors
  , ClaudeError (..)
  ) where

import Control.Exception (Exception, throwIO, try)
import Data.Aeson
  ( FromJSON (..)
  , eitherDecode
  , encode
  , object
  , withObject
  , (.:)
  , (.:?)
  , (.=)
  )
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as LBS
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Data.Text.Encoding.Error (lenientDecode)
import Network.HTTP.Client
  ( HttpException (..)
  , HttpExceptionContent (..)
  , Manager
  , Request (..)
  , RequestBody (..)
  , httpLbs
  , managerResponseTimeout
  , newManager
  , parseRequest
  , responseBody
  , responseStatus
  , responseTimeoutMicro
  )
import Network.HTTP.Client.TLS (tlsManagerSettings)
import Network.HTTP.Types.Status (statusCode)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

------------------------------------------------------------------------------
-- Configuration

-- | Settings for talking to the API: which key, which model, how long a
-- reply may be.
--
-- Create one with 'newEnv' or 'envFromEnvironment', then adjust fields with
-- record update syntax:
--
-- > env <- newEnv key
-- > let opus = env { envModel = "claude-opus-5-5" }
--
-- An 'Env' is cheap to copy and safe to share between threads; reuse it for
-- many requests rather than creating a new one each time.
--
-- 'Env' deliberately has no 'Show' instance, so the API key cannot be
-- printed or logged by accident.
data Env = Env
  { envManager   :: Manager
    -- ^ HTTP connection pool. Requests made with the same 'Manager' reuse
    -- connections.
  , envApiKey    :: ByteString
    -- ^ The API key, sent as the @x-api-key@ header and nowhere else.
  , envModel     :: Text
    -- ^ Model ID, for example 'defaultModel' or @"claude-opus-5-5"@.
  , envMaxTokens :: Int
    -- ^ Upper limit on the length of each reply, in tokens. Default 16000.
    -- If a reply hits the limit it is cut off and returned as-is.
  , envBaseUrl   :: String
    -- ^ API base URL. Default @https:\/\/api.anthropic.com@. Only change
    -- this to go through a proxy or gateway.
  }

-- | The model used unless you set 'envModel': @claude-sonnet-5-5@.
defaultModel :: Text
defaultModel = "claude-sonnet-5-5"

-- | Create an 'Env' for the given API key, with default settings
-- ('defaultModel', 16000 max tokens) and its own connection pool.
--
-- Throws 'MissingApiKey' if the key is empty. The key is not checked with
-- the API here; an invalid key shows up as an 'ApiError' with status 401 on
-- the first request.
--
-- > env <- newEnv key
-- > reply <- askClaude env "Name a Haskell typeclass."
newEnv :: String -> IO Env
newEnv key = do
  mgr <- newClaudeManager
  either throwIO pure (mkEnv mgr key)

-- | Like 'newEnv', reading the key from the @ANTHROPIC_API_KEY@ environment
-- variable. Throws 'MissingApiKey' if it is unset or empty.
--
-- Unlike 'claude' and 'claudeIO', this reads the variable every time it is
-- called.
envFromEnvironment :: IO Env
envFromEnvironment = lookupEnv "ANTHROPIC_API_KEY" >>= maybe (throwIO MissingApiKey) newEnv

-- Pure 'Env' construction around an existing 'Manager'.
mkEnv :: Manager -> String -> Either ClaudeError Env
mkEnv _ "" = Left MissingApiKey
mkEnv mgr key = Right Env
  { envManager   = mgr
  , envApiKey    = TE.encodeUtf8 (T.pack key)
  , envModel     = defaultModel
  , envMaxTokens = 16000
  , envBaseUrl   = "https://api.anthropic.com"
  }

-- http-client's default 30s response timeout is too short for long
-- generations; allow up to 10 minutes.
newClaudeManager :: IO Manager
newClaudeManager = newManager tlsManagerSettings
  { managerResponseTimeout = responseTimeoutMicro (10 * 60 * 1000000) }

------------------------------------------------------------------------------
-- Errors

-- | Everything that can go wrong with a request.
--
-- Returned as a 'Left' by the 'IO' functions and thrown as an exception by
-- 'claude' and 'claudeWithKey'.
data ClaudeError
  = MissingApiKey
    -- ^ No API key: @ANTHROPIC_API_KEY@ is unset or empty, or an empty
    -- string was passed as the key.
  | InvalidUrl String String
    -- ^ 'envBaseUrl' is not a valid URL. Fields: the URL, the reason.
  | HttpError Text
    -- ^ The request never got an answer: no network, DNS failure, TLS
    -- error, or no reply within 10 minutes. The text describes the failure;
    -- it never contains the request, so it never contains the key.
  | ApiError Int Text Text
    -- ^ The API answered with an error. Fields: HTTP status, error type,
    -- message. Common cases:
    --
    -- * 401 @authentication_error@: the key is wrong or revoked.
    -- * 400 @invalid_request_error@: for example an unknown model name.
    -- * 429 @rate_limit_error@: too many requests; wait and retry.
    -- * 529 @overloaded_error@: the API is busy; wait and retry.
  | DecodeError String
    -- ^ The API answered successfully but the reply could not be read.
    -- This points to a bug in this library; please report it.
  | Refused
    -- ^ Claude declined to answer this prompt (stop reason @refusal@).
  deriving (Show)

instance Exception ClaudeError

------------------------------------------------------------------------------
-- Calls

-- | Send one prompt and return Claude's reply, using the given 'Env'.
--
-- This is the function everything else in this module is built on. It never
-- throws for API or network problems; they come back as a 'Left'.
--
-- > env <- newEnv key
-- > r <- askClaude env "Name a Haskell typeclass."
-- > case r of
-- >   Right reply -> putStrLn reply
-- >   Left err    -> putStrLn ("Request failed: " <> show err)
askClaude :: Env -> String -> IO (Either ClaudeError String)
askClaude env prompt =
  case parseRequest (envBaseUrl env <> "/v1/messages") of
    Nothing -> pure (Left (InvalidUrl (envBaseUrl env) "unparseable base URL"))
    Just base -> do
      let body = object
            [ "model"      .= envModel env
            , "max_tokens" .= envMaxTokens env
            , "messages"   .=
                [ object [ "role" .= ("user" :: Text), "content" .= T.pack prompt ] ]
            ]
          req = base
            { method = "POST"
            , requestHeaders =
                [ ("x-api-key", envApiKey env)
                , ("anthropic-version", "2023-06-01")
                , ("content-type", "application/json")
                ]
            , requestBody = RequestBodyLBS (encode body)
            }
      result <- try (httpLbs req (envManager env))
      pure $ case result of
        Left (HttpExceptionRequest _ content) -> Left (HttpError (describeHttp content))
        Left (InvalidUrlException url why)    -> Left (InvalidUrl url why)
        Right resp ->
          decodeReply (statusCode (responseStatus resp)) (responseBody resp)

-- | Send a prompt using the key in @ANTHROPIC_API_KEY@ and return the reply,
-- or the error.
--
-- > r <- claudeIO "Name a Haskell typeclass."
-- > either print putStrLn r
--
-- The variable is read once, the first time 'claude' or 'claudeIO' is used,
-- and the result is remembered for the rest of the program.
claudeIO :: String -> IO (Either ClaudeError String)
claudeIO prompt = either (pure . Left) (`askClaude` prompt) globalEnv

-- | Send a prompt using the key in @ANTHROPIC_API_KEY@ and return the reply
-- as a plain 'String'.
--
-- > ghci> putStrLn (claude "Name a Haskell typeclass.")
-- > Functor
--
-- __This hides 'IO' behind 'unsafePerformIO'.__ That makes it handy in GHCi
-- but has consequences:
--
-- * The request is sent only when the result is first used, not where
--   'claude' appears in the code.
-- * The same prompt can get different answers from Claude, but GHC may
--   reuse one answer for identical calls.
-- * On failure it throws a 'ClaudeError' at the point the result is used.
--
-- Use 'claudeIO' when you want to control when requests happen and handle
-- errors as values.
claude :: String -> String
claude prompt = unsafePerformIO (claudeIO prompt >>= either throwIO pure)
{-# NOINLINE claude #-}

-- | Like 'claudeIO', but with the API key as the first argument instead of
-- @ANTHROPIC_API_KEY@.
--
-- > r <- claudeWithKeyIO key "Name a Haskell typeclass."
-- > either print putStrLn r
--
-- All calls share one connection pool, so calling this with many different
-- keys is fine.
claudeWithKeyIO :: String -> String -> IO (Either ClaudeError String)
claudeWithKeyIO key prompt =
  either (pure . Left) (`askClaude` prompt) (mkEnv sharedManager key)

-- | Like 'claude', but with the API key as the first argument instead of
-- @ANTHROPIC_API_KEY@.
--
-- > putStrLn (claudeWithKey key "Name a Haskell typeclass.")
--
-- Same caveats as 'claude': the request happens when the result is used,
-- and failures are thrown as 'ClaudeError'.
claudeWithKey :: String -> String -> String
claudeWithKey key prompt =
  unsafePerformIO (claudeWithKeyIO key prompt >>= either throwIO pure)
{-# NOINLINE claudeWithKey #-}

-- Process-wide connection pool for the convenience functions.
sharedManager :: Manager
sharedManager = unsafePerformIO newClaudeManager
{-# NOINLINE sharedManager #-}

-- Process-wide 'Env' for 'claude' / 'claudeIO', built once from
-- @ANTHROPIC_API_KEY@ on first use.
globalEnv :: Either ClaudeError Env
globalEnv = unsafePerformIO $ do
  mKey <- lookupEnv "ANTHROPIC_API_KEY"
  pure (maybe (Left MissingApiKey) (mkEnv sharedManager) mKey)
{-# NOINLINE globalEnv #-}

------------------------------------------------------------------------------
-- Wire format (minimal; Control.Claude.Types will replace this)

data Block = TextBlock Text | OtherBlock

instance FromJSON Block where
  parseJSON = withObject "ContentBlock" $ \o -> do
    ty <- o .: "type"
    if ty == ("text" :: Text) then TextBlock <$> o .: "text" else pure OtherBlock

data Reply = Reply [Block] (Maybe Text)

instance FromJSON Reply where
  parseJSON = withObject "Response" $ \o ->
    Reply <$> o .: "content" <*> o .:? "stop_reason"

data ErrorBody = ErrorBody Text Text

instance FromJSON ErrorBody where
  parseJSON = withObject "ErrorResponse" $ \o -> do
    e <- o .: "error"
    ErrorBody <$> e .: "type" <*> e .: "message"

decodeReply :: Int -> LBS.ByteString -> Either ClaudeError String
decodeReply code bytes
  | code >= 200 && code < 300 = do
      Reply blocks stop <- first DecodeError (eitherDecode bytes)
      if stop == Just "refusal"
        then Left Refused
        else Right (T.unpack (T.concat [t | TextBlock t <- blocks]))
  | otherwise = Left $ case eitherDecode bytes of
      Right (ErrorBody ty msg) -> ApiError code ty msg
      Left _ -> ApiError code "unparseable_error" (T.take 500 (lenientText bytes))
  where
    lenientText = TE.decodeUtf8With lenientDecode . LBS.toStrict

-- Describe a network failure without the 'Request' (whose 'Show' would
-- include the @x-api-key@ header).
describeHttp :: HttpExceptionContent -> Text
describeHttp c = case c of
  StatusCodeException r _ -> "unexpected status " <> T.pack (show (statusCode (responseStatus r)))
  TooManyRedirects _       -> "too many redirects"
  other                    -> T.pack (show other)
