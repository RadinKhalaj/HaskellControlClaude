-- | Wire-format JSON types for the Anthropic Messages API
-- (@POST /v1/messages@).
--
-- Slice 2 will add: 'Role', 'ContentBlock', 'Message', 'Request',
-- 'Response', 'Usage', 'StopReason', with field names matching the wire
-- format exactly.
module Control.Claude.Types () where
