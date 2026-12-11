# frozen_string_literal: true

require "active_support/concern"
require "money-rails/active_model/validator"
require "money-rails/active_record/monetizable"

module MoneyRails
  module ActiveModel
    # Adds `monetize` to plain Ruby objects that use ActiveModel, such as a
    # form object or a service input, with the same options as for Active
    # Record models. The subunit (for example `price_cents`) has to be an
    # attribute of the object, declared with `attr_accessor` or
    # `ActiveModel::Attributes`.
    #
    #   class Order
    #     include ActiveModel::Model
    #     include MoneyRails::ActiveModel::Monetizable
    #
    #     attr_accessor :price_cents
    #
    #     monetize :price_cents
    #   end
    module Monetizable
      extend ActiveSupport::Concern
      include MoneyRails::ActiveRecord::Monetizable
    end
  end
end
