# frozen_string_literal: true

module Aikotoba
  class ApplicationController < Aikotoba.parent_controller.constantize
    include EnabledFeatureCheckable
    include Scopable

    helper_method :confirmable?, :lockable?, :recoverable?, :registerable?, :aikotoba_scoped_path, :aikotoba_scope, :aikotoba_scope_registerable?

    def aikotoba_controller?
      true
    end

    private

    # NOTE: Takes what render takes, and hands it to the app's method if it set one
    #       (Aikotoba.page_renderer), else to render. formats: answers a format with no view
    #       (/sign_in.json) with the HTML page; without it, render would raise
    #       ActionView::MissingTemplate (a 500).
    def aikotoba_render(*args, **options)
      send(Aikotoba.page_renderer || :render, *args, formats: :html, **options)
    end

    def aikotoba_scope_registerable?
      registerable? && aikotoba_scope_config.registerable?
    end
  end
end
