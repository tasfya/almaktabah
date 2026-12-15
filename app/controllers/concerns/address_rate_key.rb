# frozen_string_literal: true

module AddressRateKey
  private

  # One IPv6 subscriber usually holds a whole /64, so count the /64.
  def address_rate_key
    address = IPAddr.new(request.remote_ip)
    address.ipv6? ? address.mask(64).to_s : address.to_s
  rescue IPAddr::Error
    request.remote_ip
  end
end
