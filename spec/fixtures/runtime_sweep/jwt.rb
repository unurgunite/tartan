require "jwt"
require "openssl"
payload = { "data" => "test" }
token = JWT.encode(payload, "secret", "HS256"); JWT.decode(token, "secret", true, {algorithm: "HS256"})
JWT.decode(token, "secret", false)
JWT.encode(payload, nil, "none")
JWT.decode(JWT.encode(payload, nil, "none"), nil, false) rescue nil
JWT::JWK.new(OpenSSL::PKey::RSA.new(2048)) rescue nil
JWT::JWK::Set.new rescue nil
puts "ok"
