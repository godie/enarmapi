class AddUserStatusExamIndexToUserExams < ActiveRecord::Migration[8.1]
  def change
    add_index :user_exams, [ :user_id, :status, :exam_id ],
              name: "index_user_exams_on_user_id_and_status_and_exam_id"
  end
end
