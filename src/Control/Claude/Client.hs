-- | A thin, explicit HTTP client for the Messages API. Plain 'IO', no
-- monad transformers.
--
-- Planned: @sendMessages :: Env -> Request -> IO (Either ClaudeError Response)@.
--
-- TODO(v0.2): streaming (server-sent events, @"stream": true@) is out of
-- scope for v0.1.
module Control.Claude.Client () where
