# frozen_string_literal: true

module Prontuno
  # Registers `Prontuno::Mailer` as the `:prontuno` Action Mailer delivery method, which also
  # adds `config.action_mailer.prontuno_settings`.
  class Railtie < ::Rails::Railtie
    initializer "prontuno.add_delivery_method", before: "action_mailer.set_configs" do
      ActiveSupport.on_load(:action_mailer) do
        add_delivery_method :prontuno, Prontuno::Mailer
      end
    end
  end
end
