module Main (main) where

import Control.Claude
import Control.Exception (try)
import Test.Tasty
import Test.Tasty.HUnit

main :: IO ()
main = defaultMain $ testGroup "control-claude"
  [ testCase "claudeWithKeyIO rejects an empty key without a request" $ do
      r <- claudeWithKeyIO "" "hello"
      case r of
        Left MissingApiKey -> pure ()
        Left e  -> assertFailure ("expected MissingApiKey, got " <> show e)
        Right _ -> assertFailure "expected MissingApiKey, got a reply"
  , testCase "newEnv rejects an empty key" $ do
      r <- try (newEnv "")
      case r of
        Left MissingApiKey -> pure ()
        Left e  -> assertFailure ("expected MissingApiKey, got " <> show e)
        Right _ -> assertFailure "expected MissingApiKey, got an Env"
  ]
