class UserAnswer < ApplicationRecord
  belongs_to :user
  belongs_to :question
  belongs_to :answer


  validates :question_id, presence: true
  validates :answer_id, presence: true
  # No se califica (como correcta ni incorrecta) una pregunta sin clave
  # confirmada. Ver enarmapi#164.
  validate :question_key_confirmed

  # Callbacks
  before_create :set_correctness

  # Scopes
  scope :correct, -> { where(is_correct: true) }
  scope :incorrect, -> { where(is_correct: false) }
  scope :recent, -> { order(created_at: :desc) }
  scope :by_question, ->(question_id) { where(question_id: question_id) }

  private

  def question_key_confirmed
    errors.add(:question, "no tiene una clave de respuestas confirmada") if question&.needs_review
  end

  def set_correctness
    self.is_correct = answer.is_correct? if answer
  end
end
