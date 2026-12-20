class Calc
  extend T::Sig

  sig { params(name: String, count: Integer).returns(String) }
  def greet(name, count = 1)
  end

  sig { params(options: T::Hash[Symbol, String]).returns(T::Array[String]) }
  def self.names(**options)
  end

  sig { params(value: T.nilable(T::Boolean)).returns(T.untyped) }
  def maybe(value = nil)
  end

  sig { params(callback: T.proc).returns(Integer) }
  def unsupported(callback)
  end
end
