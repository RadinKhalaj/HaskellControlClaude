-- | Define tools as Haskell functions and let the library drive the
-- tool-use loop.
--
-- Planned: 'Tool', an object-schema builder, and
-- @runWithTools :: [Tool] -> Text -> ClaudeT m Text@.
module Control.Claude.Tools () where
