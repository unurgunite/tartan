require "i18n"
I18n.available_locales = [:en, :de]
I18n.backend.store_translations(:en, hello: "Hi %{n}", num: 1)
I18n.t("hello", n: "x"); I18n.t("num"); I18n.exists?("hello")
I18n.locale = :en; I18n.default_locale = :en
b = I18n::Backend::Simple.new; b.store_translations(:en, a: "b"); b.translate(:en, "a")
I18n.with_locale(:en) { I18n.t("hello", n: "1") }
I18n.t("missing.key", default: "d")
I18n.t("hello", locale: :en, n: "x", raise: false)
puts "ok"
