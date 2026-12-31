Rails.application.routes.draw do
  # V2 Endpoints
  get "v2/features", to: "v2_features#index"
  get "v2/leaderboard/national", to: "v2_leaderboard#national"
  get "v2/coupons/me", to: "v2_coupons#me"
  post "v2/coupons/validate", to: "v2_coupons#validate"
  get "v2/images/bank", to: "v2_images#bank"
  get "v2/flashcards/review", to: "v2_flashcards#review"
  post "v2/flashcards/review/:id/answer", to: "v2_flashcards#answer"
  post "v2/flashcards", to: "v2_flashcards#create"
  post "v2/flashcards/batch", to: "v2_flashcards#batch"
  get "v2/knowledge-base", to: "v2_knowledge_base#index"
  get "v2/knowledge-base/articles/:id", to: "v2_knowledge_base#show_article"
  get "v2/errors/summary", to: "v2_errors#summary"
  get "v2/users/search", to: "v2_users#search"
  get "v2/users/:id/public-profile", to: "v2_users#public_profile"
  get "v2/admin/stats", to: "v2_admin#stats"
  get "v2/admin/clinical_cases/review_summary", to: "v2_admin#clinical_cases_review_summary"
  get "v2/admin/specialists/invitations", to: "v2_admin_specialists#invitations"
  post "v2/admin/specialists/invitations", to: "v2_admin_specialists#create_invitation"
  get "v2/admin/specialists/applications", to: "v2_admin_specialists#applications"
  get "v2/admin/specialists/applications/:id", to: "v2_admin_specialists#show_application"
  post "v2/admin/specialists/applications/:id/approve", to: "v2_admin_specialists#approve"
  post "v2/admin/specialists/applications/:id/reject", to: "v2_admin_specialists#reject"
  post "v2/admin/specialists/applications/:id/revoke", to: "v2_admin_specialists#revoke"
  post "v2/specialists/invitations/accept", to: "v2_specialist_applications#accept_invitation"
  get "v2/specialists/applications/me", to: "v2_specialist_applications#my_application"
  get "v2/admin/ai_settings", to: "v2_admin#ai_settings"
  put "v2/admin/ai_settings", to: "v2_admin#update_ai_settings"
  post "v2/admin/ai_settings/test", to: "v2_admin#test_ai_settings"
  get "v2/admin/flashcards/pending", to: "v2_admin#pending_flashcards"
  post "v2/admin/flashcards/:id/approve", to: "v2_admin#approve_flashcard"
  post "v2/admin/flashcards/:id/reject", to: "v2_admin#reject_flashcard"
  post "v2/admin/contributions/:id/approve", to: "v2_admin#approve_contribution"
  post "v2/admin/contributions/:id/reject", to: "v2_admin#reject_contribution"
  get "v2/admin/question_contributions/pending", to: "v2_admin#pending_question_contributions"
  post "v2/admin/question_contributions/:id/approve", to: "v2_admin#approve_question_contribution"
  post "v2/admin/question_contributions/:id/reject", to: "v2_admin#reject_question_contribution"
  put "v2/admin/flashcards/:id", to: "v2_admin#update_flashcard"
  patch "v2/admin/flashcards/:id", to: "v2_admin#update_flashcard"
  delete "v2/admin/flashcards/:id", to: "v2_admin#destroy_flashcard"
  get "v2/payments/plans", to: "v2_payments#plans"
  post "v2/payments/create-checkout-session", to: "v2_payments#create_checkout_session"
  post "v2/payments/billing-portal-session", to: "v2_payments#create_billing_portal_session"
  get "v2/payments/invoices", to: "v2_payments#invoices"
  get "v2/payments/subscription", to: "v2_payments#subscription"
  post "v2/payments/subscription/cancel", to: "v2_payments#cancel_subscription"
  post "v2/payments/webhook", to: "v2_payments#webhook"

  # Nuevas rutas unificadas
  resources :users do
    collection do
      post "login"
      post "google_login"
      post "facebook_login"
      get "me/stats", to: "users#stats"
      get "me/contributions", to: "users#contributions"
      post "me/password", to: "users#change_password"
      patch "me/username", to: "users#change_username"
      put "me/username", to: "users#change_username"
    end
    resources :achievements, only: [ :index ], controller: "users/achievements"
  end

  # Recuperacion de contrasena (sin auth: el usuario no puede iniciar sesion)
  post "users/password/forgot", to: "password_resets#create"
  post "users/password/reset", to: "password_resets#update"
  post "users/password/reset/validate", to: "password_resets#validate"
  # Ruta nombrada para el link del correo
  get "reset-password", to: "redirects#reset_password", as: :reset_password

  # Rutas de legacy para el frontend (apuntan a UsersController)
  resources :players, controller: "users" do
    collection do
      post "login", to: "users#login"
      post "google_login", to: "users#google_login"
      post "facebook_login", to: "users#facebook_login"
    end
    resources :achievements, only: [ :index ], controller: "users/achievements"
  end

  resources :categories do
    resources :clinical_cases, only: [ :index ]
  end
  post "clinical_cases/:id/image", to: "clinical_cases#upload_image"
  post "clinical_cases/:id/question_contributions", to: "clinical_cases#create_question_contribution"
  post "achievements/:id/icon", to: "achievements#upload_icon"
  resources :clinical_cases
  resources :questions
  resources :exams
  post "exams/:id/confirm_answer_keys", to: "exams#confirm_answer_keys"
  get "exams/:id/review_answer_keys", to: "exams#review_answer_keys"
  resources :achievements, only: [ :index, :create, :update, :destroy ]
  resources :user_exams, only: [ :index, :show, :create, :update ]

  get "flashcards/due", to: "flashcards#due"
  get "flashcards/due_summary", to: "flashcards#due_summary"
  post "flashcards/enroll_deck", to: "flashcards#enroll_deck"
  post "flashcards/:id/enroll", to: "flashcards#enroll"
  post "flashcards/:id/review", to: "flashcards#review"
  resources :flashcards, only: [ :index, :show ]

  resources :specialists, only: [ :index, :show ]
  resources :messages, only: [ :index, :show, :create ] do
    collection do
      get :unread_summary
    end
  end

  # Respuestas (unificadas)
  post "player_answers", to: "user_answers#create" # Mantenemos el nombre de la ruta para el frontend
  get "player_answers", to: "user_answers#index"

  post "user_answers", to: "user_answers#create"
  get "user_answers", to: "user_answers#index"

  post "ai/generate_question", to: "ai#generate_question"
  post "ai/generate_clinical_case", to: "ai#generate_clinical_case"
  post "ai/bulk_create_exam", to: "ai#bulk_create_exam"
  post "v2/ai/generate-flashcards", to: "v2_ai#generate_flashcards"
  get "v2/ai/jobs/:id", to: "v2_ai_jobs#show"

  get "leaderboard", to: "leaderboard#index"

  get "up" => "rails/health#show", as: :rails_health_check
end
