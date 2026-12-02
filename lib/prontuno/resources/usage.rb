# frozen_string_literal: true

module Prontuno
  module Resources
    # `client.usage`: plan allowance, prepaid credits, and account limits.
    class Usage < Base
      def retrieve(**options)
        get("usage", options: options)
      end
    end
  end
end
