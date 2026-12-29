class Gtk::PostBox
  # @toのアクセサを生やす
  def mastodon_get_reply_to
    @to&.first
  end

  # @quoteのアクセサを生やす
  def mastodon_get_quote
    @quote
  end
end
