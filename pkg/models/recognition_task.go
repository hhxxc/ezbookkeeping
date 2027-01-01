package models

// Recognition task status
const (
	RECOGNITION_TASK_STATUS_PENDING    uint8 = 0
	RECOGNITION_TASK_STATUS_PROCESSING uint8 = 1
	RECOGNITION_TASK_STATUS_COMPLETED  uint8 = 2
	RECOGNITION_TASK_STATUS_FAILED     uint8 = 3
)

// RecognitionTask represents an async AI receipt image recognition task stored in database
type RecognitionTask struct {
	TaskId            int64  `xorm:"PK"`
	Uid               int64  `xorm:"INDEX(IDX_recognition_task_uid_deleted_created) NOT NULL"`
	Deleted           bool   `xorm:"INDEX(IDX_recognition_task_uid_deleted_created) NOT NULL"`
	Status            uint8  `xorm:"NOT NULL"`
	Progress          uint8  `xorm:"NOT NULL"`
	ProgressText      string `xorm:"VARCHAR(64)"`
	Source            string `xorm:"VARCHAR(20)"`
	ImageExtension    string `xorm:"VARCHAR(10) NOT NULL"`
	TimezoneOffset    int16
	TimezoneName      string `xorm:"VARCHAR(64)"`
	ResultCount       int32
	ResultJson        string `xorm:"TEXT"`
	ErrorMessage      string `xorm:"VARCHAR(255)"`
	ClientIp          string `xorm:"VARCHAR(39)"`
	CreatedUnixTime   int64  `xorm:"INDEX(IDX_recognition_task_uid_deleted_created)"`
	UpdatedUnixTime   int64
	StartedUnixTime   int64
	CompletedUnixTime int64
	DeletedUnixTime   int64
}

// RecognitionTaskResponse represents a view-object of an async recognition task
type RecognitionTaskResponse struct {
	TaskId           int64                             `json:"taskId,string"`
	Status           uint8                             `json:"status"`
	Progress         uint8                             `json:"progress"`
	ProgressText     string                            `json:"progressText,omitempty"`
	Source           string                            `json:"source,omitempty"`
	CreatedAt        int64                             `json:"createdAt"`
	StartedAt        int64                             `json:"startedAt,omitempty"`
	CompletedAt      int64                             `json:"completedAt,omitempty"`
	TransactionCount int32                             `json:"transactionCount,omitempty"`
	Transactions     []*RecognizedReceiptImageResponse `json:"transactions,omitempty"`
	ErrorMessage     string                            `json:"errorMessage,omitempty"`
}

// ToRecognitionTaskResponse converts database model to view-object
func (t *RecognitionTask) ToRecognitionTaskResponse(transactions []*RecognizedReceiptImageResponse) *RecognitionTaskResponse {
	resp := &RecognitionTaskResponse{
		TaskId:           t.TaskId,
		Status:           t.Status,
		Progress:         t.Progress,
		ProgressText:     t.ProgressText,
		Source:           t.Source,
		CreatedAt:        t.CreatedUnixTime,
		StartedAt:        t.StartedUnixTime,
		CompletedAt:      t.CompletedUnixTime,
		TransactionCount: t.ResultCount,
		ErrorMessage:     t.ErrorMessage,
	}

	if len(transactions) > 0 {
		resp.Transactions = transactions
	}

	return resp
}
