Rails.application.routes.draw do
  namespace :api do
    get "search", to: "search#index"

    get "lectures/pending_downloads", to: "lectures#pending_downloads"
    post "lectures/:id/upload_video", to: "lectures#upload_video"

    get "lessons/pending_downloads", to: "lessons#pending_downloads"
    post "lessons/:id/upload_video", to: "lessons#upload_video"

    get "transcriptions/pending", to: "transcriptions#pending"
    post "transcriptions/:type/:id/upload", to: "transcriptions#upload"
  end

  get "/robots.txt", to: "robots#show", defaults: { format: "text" }
  get "/favicon.svg", to: "favicons#svg", as: :favicon_svg
  get "/sitemap.xml", to: "sitemaps#index", defaults: { format: "xml" }
  get "/sitemaps/:type(-:page).xml", to: "sitemaps#show",
      defaults: { format: "xml" },
      constraints: { type: Regexp.new(SitemapService::CONTENT_TYPES.keys.join("|")), page: /\d+/ },
      as: :sitemap_content

  authenticate :user, ->(u) { u.admin? } do
    mount MissionControl::Jobs::Engine => "/jobs"
  end

  resources :books, only: [ :index ], path: I18n.t("routes.books", default: "books")
  resources :lectures, only: [ :index ], path: I18n.t("routes.lectures", default: "lectures")
  resources :series, only: [ :index ], path: I18n.t("routes.series", default: "series")
  resources :articles, only: [ :index ], path: I18n.t("routes.articles", default: "articles")
  get I18n.t("routes.scholars", default: "scholars"), to: "scholars#index", as: :scholars

  scope ":scholar_id" do
    resources :books, only: [ :show ], path: I18n.t("routes.books", default: "books")
    resources :articles, only: [ :show ], path: I18n.t("routes.articles", default: "articles")
    resources :series, only: [ :show ], path: I18n.t("routes.series", default: "series") do
      resources :lessons, only: [ :show ], path: I18n.t("routes.lessons", default: "lessons")
    end
    resources :news, only: [ :show ], path: I18n.t("routes.news", default: "news")
    resources :fatwas, only: [ :show ], path: I18n.t("routes.fatwas", default: "fatwas")
    get "#{I18n.t("routes.lectures", default: "lectures")}/(:kind)/:id", to: "lectures#show", as: "lecture"
  end

  # Legacy: Arabic-path lessons redirects
  get I18n.t("routes.lessons", default: "lessons"), to: "lessons#legacy_index_redirect"
  get "#{I18n.t("routes.lessons", default: "lessons")}/:id", to: "lessons#legacy_redirect"

  # Legacy: English index paths → Arabic equivalents (301)
  %w[lectures fatwas news].each do |eng|
    arabic = I18n.t("routes.#{eng}", default: eng)
    next if eng == arabic
    encoded = URI::DEFAULT_PARSER.escape(arabic)
    get eng, to: redirect { |_, req|
      qs = req.query_string.present? ? "?#{req.query_string}" : ""
      "/#{encoded}#{qs}"
    }, as: nil
  end

  # Legacy: English lessons → series index
  get "lessons", to: "lessons#legacy_index_redirect", as: nil

  get "#{I18n.t("routes.news", default: "news")}/:id", to: "news#legacy_redirect", as: :legacy_news
  get "#{I18n.t("routes.fatwas", default: "fatwas")}/:id", to: "fatwas#legacy_redirect", as: :legacy_fatwa

  # Legacy: English show paths
  get "news/:id", to: "news#legacy_redirect", as: nil
  get "fatwas/:id", to: "fatwas#legacy_redirect", as: nil
  get "books/:id", to: "books#legacy_redirect", constraints: { id: /\d+/ }
  get "series/:id", to: "series#legacy_redirect", constraints: { id: /\d+/ }
  get "lectures/:id", to: "lectures#legacy_redirect", constraints: { id: /\d+/ }
  resources :news, only: [ :index ], path: I18n.t("routes.news", default: "news")
  resources :fatwas, only: [ :index ], path: I18n.t("routes.fatwas", default: "fatwas")

  # Generic play route for all playable resources
  get "play/:resource_type/:id", to: "play#show", as: "play"
  get "play/stop", to: "play#stop", as: "stop_play"

  # Static pages
  get "about", to: "about#index"

  get "up" => "rails/health#show", as: :rails_health_check

  if Rails.env.development?
    get "theme-playground", to: "theme_playground#index"
  end

  devise_for :users, skip: [ :registrations ]
  authenticate :user do
    mount Avo::Engine => "/avo"
  end

  # Learner accounts and programs. Always drawn (so the Devise learner helpers
  # exist everywhere) but matched only on the sites below, or for a signed-in
  # staff admin who previews them before launch; elsewhere these paths 404.
  # Drawn after `devise_for :users` so staff stay Devise's default scope.
  staff_admin = ->(request) { request.env["warden"]&.authenticate(scope: :user)&.admin? }

  # Signing up and enrolling: only where a program is published
  # (Domain#learners_enabled?).
  constraints(->(request) { Domain.for_request_host(request.host)&.learners_enabled? || staff_admin.call(request) }) do
    devise_scope :learner do
      resource :registration, only: [ :new, :create ], path: "learners",
        path_names: { new: "sign_up" }, controller: "learners/registrations", as: :learner_registration
    end

    resources :programs, only: [ :index, :show ], path: I18n.t("routes.programs", default: "programs") do
      resources :enrollments, only: :create
    end
  end

  # An existing learner's account, progress, certificates and mail links stay
  # reachable on any site that carries a program, even while it is unpublished
  # (Domain#learner_accounts?).
  constraints(->(request) { Domain.for_request_host(request.host)&.learner_accounts? || staff_admin.call(request) }) do
    # Password reset and confirmation mail need a mail provider; until then
    # those routes stay undrawn.
    devise_for :learners, controllers: { sessions: "learners/sessions", passwords: "learners/passwords", confirmations: "learners/confirmations" },
      skip: [ :registrations, *([ :passwords, :confirmations ] unless Rails.configuration.x.learner_mail_enabled) ]

    resources :certificates, only: :show, path: I18n.t("routes.certificates", default: "certificates")

    get "reminders/off/:token", to: "reminder_opt_outs#show", as: :reminder_opt_out
    post "reminders/off/:token", to: "reminder_opt_outs#create"

    scope "my", module: "learner_area" do
      get "/", to: "dashboard#show", as: :learner_dashboard
      resources :cohorts, only: :show, as: :learner_cohorts do
        resources :completions, only: [ :create, :destroy ]
        get "play/:program_item_id", to: "plays#show", as: :play
        get "lessons/:program_item_id", to: "lessons#show", as: :lesson
        resources :positions, only: :update, param: :program_item_id
        resource :reminders, only: :update
        resources :exams, only: :show do
          post :submit, on: :member
        end
      end
      resource :account, only: [ :show, :update, :destroy ], as: :learner_account
    end
  end

  root "home#index"

  get "/podcasts/feed", to: "podcasts#feed", as: "podcast_feed", defaults: { format: "xml" }

  # A scholar's landing page; also the prefix of every item URL. Drawn after
  # every other one-segment path so it never shadows them.
  # turbo-rails draws its one-segment *_historical_location routes after these.
  get ":scholar_id", to: "scholars#show", as: :scholar, format: false,
    constraints: ->(request) { !request.path.end_with?("_historical_location") }

  # Last, so it only catches paths nothing above matched. Active Storage
  # (/rails/) and turbo-rails (/*_historical_location) draw their routes after
  # the app's, so they must stay out of it.
  match "*path", to: "not_found#show", via: :all, format: false,
    constraints: ->(request) { !request.path.start_with?("/rails/") && !request.path.end_with?("_historical_location") }
end
