;; Admission uses the index. Only the selected task enters the agent prompt.
(= (task-open-frames)
   (collapse
      (let* (($refs (cfv2FrameIndexSpace))
             ((FrameRef (frameID $id) $_ (space Active) (source UserDirective)
                        $_ (status $status) $_ $_ $_ $_ $_ $_)
                (superpose $refs))
             (True (is-member $status (Active Suspended Blocked))))
         ($id $status))))

;; Retirement moves the title from the open task list into the frame index.
(= (task-retired-frames)
   (collapse
      (let* (($refs (cfv2FrameIndexSpace))
             ((FrameRef (frameID $id) $_ (space Completed) (source UserDirective)
                        $_ (status Completed) (frame-mode Fast) $_ $_ $_ $_ (task-title $title))
                (superpose $refs))
             (True (!= $title ())))
         ($id $title))))

(= (task-admit $message)
   (let* (($router (get-state &task-router))
          (($action $choice $input)
             (py-call (.route $router $message (task-open-frames)
                              (maxOutputToken) (reasoningMode) (task-retired-frames)))))
      (case $action (
         (clarify (task-inform $router $message $choice))
         (create (let (NewframeID $id) (cfv2-create-frame-from-user-message $input)
                    (task-focus $id $choice $input)))
         (reopen (let ($id $title) $choice (task-reopen $id $title $input)))
         (reuse (task-focus $choice "" $input))))))

(= (task-inform $router $message $text)
   (progn
      (change-state! &error ())
      (if (py-call (.inform $router $text))
          (addToHistory $message ((TaskClarification $text)) True)
          (addToHistory $message (DeliveryFailed TaskClarification) True))
      (ContextHandled)))

;; A worker can queue another user request without changing focus.
(= (task-create-for-current $description)
   (let* (($router (get-state &task-router))
          ($current (cfv2-root-current-frame-id)))
      (if (py-call (.can_create $router $current $description))
          (let (NewframeID $id) (cfv2-create-frame-from-user-message $description)
             (progn
                (py-call (.attach $router $id $description))
                (NewframeID $id)))
          (Error () "Provide a description during a user task."))))

;; User tasks and autonomous work have separate frame lists.
(= (task-visible $records)
   (let $source (if (== (get-state &cfv2-current-source) UserDirective) UserDirective AgentDirective)
      (filter-atom $records $record (is-member (source $source) $record))))

(= (task-runnable-refs)
   (if (== (cfv2FrameIndexSpace) ()) () (cfv2-frame-refs-by-status Active)))

;; Only an incoming message can resume suspended, blocked or retired work.
(= (task-request-switch $requested)
   (let $matches
      (collapse
         (let* (($refs (task-visible (task-runnable-refs)))
                ((FrameRef (frameID $id) $_ (space Active) $_ $_ (status Active)
                           (frame-mode $mode) $_ $_ $_ $_ $_) (superpose $refs))
                (True (== $mode (cfv2-root-mode)))
                (True (py-call (operator.eq $id $requested))))
            $id))
      (case $matches (
         (($id) (task-request-transition Switch $id))
         ($_ (Error () "Choose a visible Active frame in the current mode."))))))

;; Each task owns its outstanding tool call/response pair across interruptions.
(= (task-save-feedback)
   (progn
      (if (cfv2-has-current-frame)
          (change-state! &task-feedback
              (cons ((cfv2-root-current-frame-id) (messagesGet) (get-state &lastresults)
                     (get-state &lastsend) (get-state &task-instruction))
                    (get-state &task-feedback))) ())
      (messagesClear)
      (change-state! &lastresults "")))

(= (task-restore-feedback)
   (let* (($id (cfv2-root-current-frame-id))
          ($saved (get-state &task-feedback))
          ($mine (filter-atom $saved $item (== (car-atom $item) $id))))
      (progn
         (change-state! &task-feedback (filter-atom $saved $item (!= (car-atom $item) $id)))
         (case $mine (
             ((($_ $messages $results $sent $instruction)) (progn
                 (change-state! &task-instruction $instruction)
                 (change-state! &messages_all $messages)
                 (change-state! &lastsend $sent)
                 (change-state! &lastresults $results)))
             ($_ (progn
                 (change-state! &task-instruction "")
                 (change-state! &lastsend ""))))))))

;; Loading a saved copy over the live frame would discard recent work.
(= (task-load $id)
   (if (!= $id (cfv2-root-current-frame-id))
       (progn (task-save-feedback) (cfv2-load-frame $id) (task-restore-feedback)) ()))

(= (task-focus $id $title $message)
   (progn
      (cfv2-set-root-mode Fast)
      (task-load $id)
      ;; New frames already hold their full directive in deliverables. A correction
      ;; must survive tool calls even when its history event has been shortened.
      (change-state! &lastsend "")
      (if (!= (get-state &cfv2-current-status) Active) (task-set-status Active) ())
      (py-call (.attach (get-state &task-router) $id $title))
      (if (!= $title "") $message (task-continue $message))))

(= (task-continue $message)
   (let $previous (get-state &task-instruction)
      (progn
         (cfv2-record-message-for-current-frame $message)
         (change-state! &task-instruction
            (if (== $previous "") $message
                (strings-concat ($previous (newline) $message))))
         (get-state &task-instruction))))

;; Validate the stored frame before interrupting the current task.
(= (task-retired-snapshot $id)
   (let* (($frame (cfv2-get-frame $id &cfv2-completed-framespace))
          (True (is-member (source UserDirective) $frame))
          (True (is-member (status Completed) $frame))
          (True (is-member (frame-mode Fast) $frame)))
      $frame))

(= (task-reopen $id $title $message)
   (case (collapse (task-retired-snapshot $id)) (
      (($snapshot) (progn
         (cfv2-set-root-mode Fast)
         (task-save-feedback)
         (cfv2-load-snapshot $snapshot)
         (task-restore-feedback)
         (change-state! &cfv2-current-completed-timestamp ())
         (change-state! &cfv2-current-completed-summary ())
         (cfv2-update-current-history-summary FrameReopened NewUserRequest)
         (task-set-status Active)
         (change-state! &cfv2-completed-framespace (cfv2-remove-frame $id &cfv2-completed-framespace))
         (py-call (.attach (get-state &task-router) $id $title))
         (task-continue $message)))
      ($_ (task-inform (get-state &task-router) $message "The selected task is unavailable.")))))

;; User work always runs first. Suspended and blocked frames are indexed but
;; never selected. Leave a manual mode selection alone until there is work.
(= (task-schedule)
   (if (cfv2-has-current-frame) ()
       (if (== (task-runnable-refs) ()) ()
           (progn
              (cfv2-set-root-mode Fast)
              (cfv2-select-next-frame)
              (if (cfv2-has-current-frame) ()
                  (progn (cfv2-set-root-mode Slow) (cfv2-select-next-frame)))
              (if (cfv2-has-current-frame) (task-restore-feedback) ())))))

(= (task-set-status $status)
   (let $id (cfv2-root-current-frame-id)
      (progn
         (cfv2-set-goal-state $status)
         (change-state! &cfv2-current-status $status)
         (cfv2-touch-current-frame)
         (cfv2-add-and-remove $id (cfv2-current-frame) &cfv2-active-framespace)
         (cfv2-add-and-remove $id (cfv2-make-frame-ref-from-current $id &cfv2-active-framespace)
                              &cfv2-frame-indexspace))))

;; Apply the transition only after the originating batch has finished. Neither
;; send nor completion can redirect a later result into another task.
(= (task-request-transition $state $summary)
   (if (not (cfv2-has-current-frame)) (Error () "No focused task.")
       (if (and (== (get-state &cfv2-current-source) AgentDirective)
                (is-member $state (Suspended Blocked)))
           (Error () "Only user tasks can wait for user input.")
           (if (== (get-state &task-transition) ())
               (progn (change-state! &task-transition ($state $summary)) TRANSITION-REQUESTED)
               (progn (change-state! &task-transition Conflict)
                      (Error () "Choose one task state per turn."))))))

;; The cache is free between saving a user checkpoint and scheduling more work.
;; Retirement stores the frame without declaring the underlying goal satisfied.
(= (task-retire $id)
   (if (is-member ($id Suspended) (task-open-frames))
       (let* (($_ (cfv2-set-root-mode Fast))
              ($_ (cfv2-load-frame $id))
              ((TaskCheckpoint $summary) (car-atom (get-state &cfv2-current-results)))
              ($title (swrite (py-call (.title (get-state &task-router) $id))))
              (FRAME-COMPLETED-STORED-STM (cfv2-store-stm $summary $title)))
          (py-call (.finish (get-state &task-router) $id)))
       ()))

(= (task-pause $id $state $summary)
   (progn
      (change-state! &cfv2-current-results
         (cons (TaskCheckpoint $summary)
            (filter-atom (get-state &cfv2-current-results) $entry
               (!= (car-atom $entry) TaskCheckpoint))))
      (if (== $state LTM) (remember (cfv2-frame-memory TaskCheckpoint LTM $summary)) ())
      (task-set-status (if (== $state Blocked) Blocked Suspended))
      (cfv2-clear-current-frame-cache)
      (case (py-call (.release (get-state &task-router) $id $state)) (
         (($old) (task-retire $old))
         ($_ ())))))

(= (task-apply $id $state $summary)
   (if (== (get-state &cfv2-current-source) AgentDirective)
       (if (== $state STM)
           (cfv2-complete-current-frame-to-stm $summary)
           (cfv2-complete-current-frame-to-ltm $summary))
       (task-pause $id $state $summary)))

;; Only an explicit transition can release focus.
(= (task-after-tools $id $commands)
   (let $transition (get-state &task-transition)
      (progn
         (change-state! &task-transition ())
         (if (and (== $id (cfv2-root-current-frame-id)) (== (get-state &error) ()))
             (case $transition (
                ((Switch $target)
                   (if (== (size-atom $commands) 1)
                       (task-load $target)
                       (change-state! &lastresults "Call switch-frame alone. Focus is unchanged.")))
                (($state $summary)
                   (case (catch (once (task-apply $id $state $summary))) (
                      ((Error $_ $_)
                         (change-state! &lastresults "Task transition failed. Check the task and retry without repeating the reply."))
                      ($_ (progn
                         (messagesClear)
                         (change-state! &lastresults "")
                         (change-state! &task-instruction "")
                         ;; Ordinary completion may already have selected the next frame.
                         (if (cfv2-has-current-frame) (task-restore-feedback) (cfv2-set-root-mode Slow)))))))
                ($_ ()))) ())
         (task-schedule))))
