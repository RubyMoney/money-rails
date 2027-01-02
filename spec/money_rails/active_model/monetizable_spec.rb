# frozen_string_literal: true

require "spec_helper"

describe MoneyRails::ActiveModel::Monetizable do
  def build_class(&block)
    Class.new do
      include ActiveModel::Model
      include MoneyRails::ActiveModel::Monetizable

      def self.name
        "Order"
      end

      class_eval(&block)
    end
  end

  context "with an attr_accessor subunit" do
    let(:klass) do
      build_class do
        attr_accessor :price_cents, :currency

        monetize :price_cents
      end
    end

    it "reads the subunit as a Money object" do
      order = klass.new(price_cents: 1500)

      expect(order.price).to eq(Money.new(1500, Money.default_currency))
    end

    it "writes the subunit when the money attribute is set" do
      order = klass.new
      order.price = Money.new(2599, "EUR")

      expect(order.price_cents).to eq(2599)
    end

    it "converts a numeric value to the subunit" do
      order = klass.new(price: 12.34)

      expect(order.price_cents).to eq(1234)
    end

    it "keeps the monetized attributes of the class" do
      expect(klass.monetized_attributes).to eq("price" => "price_cents")
    end

    it "reflects on the currency attribute" do
      with_currency_attribute = build_class do
        attr_accessor :price_cents, :price_currency

        monetize :price_cents
      end

      expect(with_currency_attribute.monetized_attributes(details: true)[:price][:currency_column]).to eq("price_currency")
      expect(klass.monetized_attributes(details: true)[:price][:currency_column]).to be_nil
    end

    it "is valid for a number and invalid for text" do
      expect(klass.new(price: "12.5")).to be_valid

      order = klass.new(price: "abc")
      expect(order).not_to be_valid
      expect(order.errors[:price]).to be_present
    end

    it "validates the subunit too" do
      expect(klass.new(price_cents: "x")).not_to be_valid
    end
  end

  context "with the :with_currency option" do
    let(:klass) do
      build_class do
        attr_accessor :price_cents

        monetize :price_cents, with_currency: :gbp
      end
    end

    it "uses the attribute currency" do
      order = klass.new(price_cents: 100)

      expect(order.price.currency).to eq(Money::Currency.find(:gbp))
      expect(order.currency_for_price).to eq(Money::Currency.find(:gbp))
    end
  end

  context "with the :with_model_currency option" do
    let(:klass) do
      build_class do
        attr_accessor :price_cents, :currency

        monetize :price_cents, with_model_currency: :currency
      end
    end

    it "reads the currency from the object and writes it back" do
      order = klass.new(price_cents: 100, currency: "JPY")
      expect(order.price.currency).to eq(Money::Currency.find(:jpy))

      order.price = Money.new(500, "USD")
      expect(order.currency).to eq("USD")
    end
  end

  context "with :allow_nil" do
    let(:klass) do
      build_class do
        attr_accessor :price_cents

        monetize :price_cents, allow_nil: true
      end
    end

    it "accepts and returns nil" do
      order = klass.new(price: "")

      expect(order.price).to be_nil
      expect(order.price_cents).to be_nil
      expect(order).to be_valid
    end
  end

  context "with ActiveModel::Attributes" do
    let(:klass) do
      Class.new do
        include ActiveModel::Model
        include ActiveModel::Attributes
        include MoneyRails::ActiveModel::Monetizable

        def self.name
          "Order"
        end

        attribute :price_cents, :integer

        monetize :price_cents
      end
    end

    it "round-trips through the typed attribute" do
      order = klass.new(price: "3.50")

      expect(order.price_cents).to eq(350)
      expect(order.price).to eq(Money.new(350, Money.default_currency))
    end
  end

  it "raises when the name cannot be inferred" do
    expect do
      build_class do
        attr_accessor :price

        monetize :price
      end
    end.to raise_error(ArgumentError, /Unable to infer/)
  end
end
